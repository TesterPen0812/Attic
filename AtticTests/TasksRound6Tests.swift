import AppKit
import Combine
import SwiftData
import SwiftUI
import XCTest
@testable import Attic

/// Round 6: the owner's decided design changes and the two navigation bugs
/// found by hand (a hard swipe crossing pages, a click on Done landing on
/// Later), plus Done rows taking clicks.
@MainActor
final class TasksRound6Tests: XCTestCase {
    // MARK: - The real pager: every tab from every other

    /// The page hosted in a window, as the panel hosts it: selecting a tab
    /// (as a click does, with its slide) scrolls the pager exactly there.
    #if ATTIC_GENERATED_TESTS
    func testEveryTabLandsOnItsOwnPageFromEveryOther() throws {
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        let tabs = TasksTab.allCases
        for from in tabs {
            for to in tabs where to != from {
                hosted.go(to: from)
                XCTAssertEqual(hosted.shownPage(), tabs.firstIndex(of: from), "on \(from)")
                hosted.go(to: to)
                XCTAssertEqual(hosted.model.tab, to)
                XCTAssertEqual(hosted.shownPage(), tabs.firstIndex(of: to), "\(to) from \(from) lands on \(to)")
            }
        }
    }
    #endif

    // MARK: - Done rows take clicks (the owner's item 23)

    /// The Done log's rows are selected by a click, ⇧-click extends and
    /// ⌘-click toggles, as on Now and Later, including the row resting just
    /// above the add bar (round 5's CI: "Pay rent" sat in the lists' bottom
    /// margin, where a scroll view takes no clicks). Restore on the
    /// selection is one step.
    #if !ATTIC_GENERATED_TESTS
    func testDoneRowsAreClickSelectableAndRestoreTogether() throws {
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        hosted.go(to: .done)
        let places = hosted.rowPlaces()
        for title in ["Send invoice", "Water the plants", "Call the bank", "Pay rent"] {
            XCTAssertNotNil(places[title], "a click selects \(title) (found \(places))")
        }
        let order = hosted.model.doneDays().flatMap(\.rows)
        let id = { (title: String) in order.first { $0.model.title == title }!.id }
        hosted.model.clearSelection()
        hosted.click(y: places["Water the plants"]!)
        XCTAssertEqual(hosted.model.selection, [id("Water the plants")])
        hosted.click(y: places["Pay rent"]!, modifiers: .shift)
        let from = order.firstIndex { $0.model.title == "Water the plants" }!
        let to = order.firstIndex { $0.model.title == "Pay rent" }!
        XCTAssertEqual(hosted.model.selection, Set(order[from...to].map(\.id)), "⇧-click extends")
        hosted.click(y: places["Call the bank"]!, modifiers: .command)
        XCTAssertFalse(hosted.model.selection.contains(id("Call the bank")), "⌘-click takes one out")
        let selected = hosted.model.orderedSelection()
        XCTAssertEqual(selected, order.map(\.id).filter(hosted.model.selection.contains), "in the log's order")

        hosted.page.actions(for: id("Pay rent"), in: .done).restoreToNow?()
        hosted.model.settlePendingCompletionAcknowledgements()
        for task in selected {
            XCTAssertNotEqual(hosted.store.listedTask(withID: task)?.status, .done, "restored together")
        }
        hosted.model.undo()
        for task in selected {
            XCTAssertEqual(hosted.store.listedTask(withID: task)?.status, .done, "one undo puts every one back")
        }
    }

    /// ⌘F on Done, with the add bar holding the keyboard (as the panel
    /// opens): the search takes the tabs' line with the keyboard in it
    /// (CI run 1: the field showed without it).
    func testCommandFOnDoneGivesTheSearchTheKeyboard() throws {
        try requireKeyWindowTests()
        // The apps' Edit menu has Find on ⌘F, sent to the text view with
        // the keyboard (CI run 3: it took ⌘F from the page).
        let saved = NSApp.mainMenu
        let menu = NSMenu()
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        edit.submenu = NSMenu(title: "Edit")
        let find = NSMenuItem(title: "Find…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        edit.submenu?.addItem(find)
        menu.addItem(edit)
        NSApp.mainMenu = menu
        defer { NSApp.mainMenu = saved }
        let hosted = try Hosted(height: 520, addBarFocused: true)
        defer { hosted.close() }
        XCTAssertTrue(hosted.window.firstResponder is AtticTokenTextView, "the add bar has the keyboard")
        hosted.go(to: .done)
        hosted.press("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(hosted.searchHasKeyboard, "⌘F puts the keyboard in the search: \(String(describing: hosted.window.firstResponder))")
        hosted.press("i", keyCode: 34)
        hosted.press("n", keyCode: 45)
        XCTAssertEqual(hosted.model.doneSearch, "in", "typing goes into the search, the first letter kept")
        hosted.press("\u{1B}", keyCode: 53)
        XCTAssertEqual(hosted.model.doneSearch, "", "Esc ends the search")
        XCTAssertFalse(hosted.searchHasKeyboard)
        // Right after Esc, ⌘F opens it again.
        hosted.press("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(hosted.searchHasKeyboard, "⌘F again after Esc: \(String(describing: hosted.window.firstResponder))")
        hosted.press("\u{1B}", keyCode: 53)
        // On Now too since follow-up part 2 (item 6): Now's own Find.
        hosted.go(to: .now)
        hosted.press("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(hosted.searchHasKeyboard, "⌘F is Now's Find")
        XCTAssertNotNil(hosted.window.contentView.flatMap { AtticTabsSearchField.searchField(in: $0, placeholder: "Search Now") })
        hosted.press("\u{1B}", keyCode: 53)
    }

    /// A card may lose its editor's native first responder intermittently.
    /// Even if a Tasks row then has focus, letters cannot start Done search
    /// until the card has closed. The closed case is the positive control.
    func testOpenComposerBlocksDonePageTypingAfterTextFocusIsLost() throws {
        try requireKeyWindowTests()
        final class CardState { var isOpen = true }
        let card = CardState()
        let hosted = try Hosted(height: 520, composerIsOpen: { card.isOpen })
        defer { hosted.close() }
        hosted.go(to: .done)
        let positions = hosted.rowPlaces()
        let row = try XCTUnwrap(positions.values.first, "a Done row to own keyboard focus")
        hosted.click(y: row)
        XCTAssertEqual(hosted.model.selection.count, 1)
        XCTAssertFalse(AtticTextInput.hasKeyboard, "no text field protects the page key handler")

        hosted.press("q", keyCode: 12)
        XCTAssertEqual(hosted.model.doneSearch, "", "an open composer blocks Done's type-to-search")

        card.isOpen = false
        hosted.press("q", keyCode: 12)
        XCTAssertEqual(hosted.model.doneSearch, "q", "the same focused row can start search after the card closes")
    }

    /// A click on Done's magnifier, with the add bar holding the keyboard:
    /// the field takes the tabs' line and the keyboard (CI run 1).
    func testTheMagnifierGivesTheSearchTheKeyboard() throws {
        try requireKeyWindowTests()
        // The panel design (Accepted 2026-10-29/30, "Top row and bottom
        // bar"): Now · Backlog · Done on the top row's right, then •••, then
        // the magnifier at the row's end.
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        let layout = PanelPageLayout(cornerSize: 52, panelSize: CGSize(width: AtticLayout.panelSize.width, height: 520))
        let y = layout.headerBottom - AtticControlSize.headerControl / 2
        let control = PanelTopRowLayout.control, gap = PanelTopRowLayout.gap
        let rowEnd = AtticLayout.panelSize.width - layout.chromeInsets.trailing
        let magnifierX = rowEnd - control / 2
        let tabsEnd = rowEnd - control - gap - control - PanelTopRowLayout.switchGap
        let doneX = tabsEnd - TasksTopTabsMetrics.inset - TasksTopTabsMetrics.cell.width / 2
        // A click on the Done tab, as a person arrives there.
        hosted.click(y: y, x: doneX)
        XCTAssertEqual(hosted.model.tab, .done)
        hosted.spin(1)
        hosted.click(y: y, x: magnifierX)
        XCTAssertTrue(hosted.searchFieldShown, "the magnifier opens the search")
        XCTAssertNotNil(hosted.window.contentView.flatMap { AtticTabsSearchField.searchField(in: $0, placeholder: "Search done tasks") },
                        "the field's own text field is found by its prompt (the keyboard's fallback)")
        hosted.spin(0.4)
        XCTAssertTrue(hosted.searchHasKeyboard, "with the keyboard in it: \(String(describing: hosted.window.firstResponder))")
    }

    func testTheClearPartOfTheListRunsToTheBottomStack() {
        let margin = TasksViewport.bottomMargin(bottomInset: 12)
        XCTAssertEqual(margin, AtticControlSize.addBarHeight + 12, "only the add bar's zone is margin")
        let clearance = TasksViewport.bottomClearance(stackHeight: TasksViewport.reservedStack, bottomInset: 12)
        let row = CGRect(x: 0, y: 200, width: 300, height: 34)
        func reveal(_ frame: CGRect?) -> TasksViewport.Reveal {
            TasksViewport.reveal(frame: frame, height: 34, viewport: 520, listTop: 100, bottomMargin: margin, bottomClearance: clearance)
        }
        XCTAssertEqual(reveal(row), .none, "in view: no scroll")
        XCTAssertEqual(reveal(row.offsetBy(dx: 0, dy: -150)), .minimal, "above: the least scroll")
        XCTAssertEqual(reveal(nil), .minimal, "not laid out yet")
        guard case let .bottom(fraction) = reveal(CGRect(x: 0, y: 520 - clearance, width: 300, height: 34)) else {
            return XCTFail("a row in the strip's room is brought above it")
        }
        // Its bottom lands on the clearance line: row top in the visible
        // part = fraction × (visible − height).
        let visible = 520 - margin - 100
        let bottom = 100 + fraction * (visible - 34) + 34
        XCTAssertEqual(bottom, 520 - clearance, accuracy: 0.5)
    }
    #endif
    // MARK: - CU recheck 4b (P2s)

    private func post(_ hosted: Hosted, key characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hosted.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)), atStart: false)
        }
        Hosted.pumpEvents()
        hosted.spin(0.3)
    }

    private func click(_ hosted: Hosted, on view: NSView) throws {
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)), atStart: false)
        }
        Hosted.pumpEvents()
        hosted.spin(0.5)
    }

    /// Done search, ↓ into the results, a click back on the query's text,
    /// ↓ again: the field takes the keyboard back, and ↓ reaches the
    /// results again (CU recheck 4b, P2: the click left the keyboard with
    /// the panel and ↓ did nothing).
    #if !ATTIC_GENERATED_TESTS
    func testAClickBackOnTheQueryTextLetsDownReachTheResultsAgain() throws {
        try requireKeyWindowTests()
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        hosted.window.makeKey()
        hosted.go(to: .done)
        hosted.model.beginSearch()
        hosted.spin(0.8)
        let content = try XCTUnwrap(hosted.window.contentView)
        let field = try XCTUnwrap(AtticTabsSearchField.searchField(in: content, placeholder: "Search done tasks"))
        func fieldHasKeyboard() -> Bool {
            ((hosted.window.firstResponder as? NSTextView)?.delegate as? NSTextField) === field
        }
        XCTAssertTrue(fieldHasKeyboard(), "the search has the keyboard")
        hosted.model.typeDoneSearch("the")
        hosted.model.flushDoneSearchInput()
        hosted.spin(0.3)
        let first = try XCTUnwrap(hosted.model.doneDays().first?.rows.first?.id, "results")
        XCTAssertTrue(fieldHasKeyboard(), "the search still has the keyboard")
        try post(hosted, key: String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125)
        XCTAssertEqual(hosted.model.keyboardFocus?.id, first, "↓ reaches the first result")
        XCTAssertFalse(fieldHasKeyboard())

        try click(hosted, on: field)
        XCTAssertTrue(fieldHasKeyboard(), "a click on the query's text gives the field the keyboard: \(String(describing: hosted.window.firstResponder))")
        XCTAssertNil(hosted.model.keyboardFocus, "no row keeps the keyboard")
        try post(hosted, key: String(UnicodeScalar(NSDownArrowFunctionKey)!), keyCode: 125)
        XCTAssertEqual(hosted.model.keyboardFocus?.id, first, "↓ reaches the first result again")
        XCTAssertEqual(hosted.model.selection, [first])
    }

    /// The composer has the keyboard and a Later row is selected (CU
    /// recheck 4b, P2): ⌘Return with no draft opens the row's page; with
    /// a draft it stays the composer's (it adds the task).
    func testCommandReturnInTheComposerOpensTheSelectedRowsPageOnlyWithoutADraft() throws {
        try requireKeyWindowTests()
        XCTAssertTrue(TasksPage.typingFieldPasses(AtticTaskShortcut.page, composerDraft: "a draft"), "⇧⌘I: no field acts on it")
        XCTAssertTrue(TasksPage.typingFieldPasses(AtticTaskShortcut.openPage, composerDraft: "  "))
        XCTAssertTrue(TasksPage.typingFieldPasses(AtticTaskShortcut.openPage, composerDraft: nil), "Find has no ⌘Return")
        XCTAssertFalse(TasksPage.typingFieldPasses(AtticTaskShortcut.openPage, composerDraft: "Call"), "a draft's ⌘Return adds it")
        for kept in [AtticTaskShortcut.copy, AtticTaskShortcut.duplicate] + AtticTaskShortcut.priorities {
            XCTAssertFalse(TasksPage.typingFieldPasses(kept, composerDraft: nil), "the field keeps \(kept)")
        }

        // The files list is gone (Accepted 2026-11-01 "Task rows: no
        // paperclip count"): ⌘Return opens the row's page, as the shell does.
        final class Opened { var ids: [UUID] = [] }
        let opened = Opened()
        var services = TasksPageServices()
        services.openTaskNote = { opened.ids.append($0) }
        let hosted = try Hosted(height: 520, services: services)
        defer { hosted.close() }
        hosted.window.makeKey()
        hosted.go(to: .backlog)
        let later = try XCTUnwrap(hosted.model.rows(for: .backlog).first?.id)
        hosted.model.selectOnly(later)
        hosted.focus.addBar = true
        hosted.model.objectWillChange.send()
        hosted.spin(0.5)
        XCTAssertTrue(hosted.window.firstResponder is AtticTokenTextView, "the composer has the keyboard")
        try post(hosted, key: "\r", keyCode: 36, modifiers: .command)
        hosted.spin(0.3)
        XCTAssertEqual(opened.ids, [later], "⌘Return with no draft opens the selected row's page")

        opened.ids = []
        hosted.model.addBar = TaskAddBarText(text: "Call the plumber")
        hosted.spin(0.3)
        let before = Set(hosted.model.rows(for: .backlog).map(\.id) + hosted.model.rows(for: .now).map(\.id))
        try post(hosted, key: "\r", keyCode: 36, modifiers: .command)
        hosted.spin(0.3)
        XCTAssertFalse(opened.ids.contains(later), "with a draft, ⌘Return is the composer's")
        let added = Set(hosted.model.rows(for: .backlog).map(\.id) + hosted.model.rows(for: .now).map(\.id)).subtracting(before)
        XCTAssertEqual(added.count, 1, "the draft was added")
    }
    #endif

    // MARK: - Done's first results: a new query's rows in the last query's views

    private func doneRow(_ id: UUID, _ title: String) -> TasksListRow {
        TasksListRow(id: id, model: AtticTaskRowModel(id: id, title: title, state: .done), status: .done, subtasks: [])
    }

    /// `TasksDoneSlots`: a task keeps its row's view within a query; a new
    /// query takes the last query's views in order only when the page says
    /// the rows are interchangeable, and asks only when the query changed.
    #if !ATTIC_GENERATED_TESTS
    func testDoneSlotsKeepATasksViewAndPassViewsOnOnlyForANewQuery() {
        let slots = TasksDoneSlots()
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let yesterday = today.addingTimeInterval(-86_400)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        var asked = 0
        func lines(_ days: [TasksDoneDay], _ query: String, _ interchangeable: Bool) -> [TasksDoneLine] {
            slots.lines(for: days, query: query, interchangeable: { asked += 1; return interchangeable })
        }
        func rowSlots(_ lines: [TasksDoneLine]) -> [Int] { lines.filter { !$0.id.heading }.map(\.id.slot) }
        func headingSlots(_ lines: [TasksDoneLine]) -> [Int] { lines.filter { $0.id.heading }.map(\.id.slot) }

        let all = lines([TasksDoneDay(id: today, title: "Today", rows: [doneRow(a, "A"), doneRow(b, "B")]),
                         TasksDoneDay(id: yesterday, title: "Yesterday", rows: [doneRow(c, "C")])], "", true)
        XCTAssertEqual(asked, 0, "the first lines have no views to pass on")
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "every line has its own view")
        XCTAssertEqual(all.compactMap { if case let .row(row) = $0.content { row.id } else { nil } }, [a, b, c], "lines keep the days' order")

        // The same query: a task keeps its view, a new task gets a new one.
        let same = lines([TasksDoneDay(id: today, title: "Today", rows: [doneRow(b, "B"), doneRow(d, "D")])], "", true)
        XCTAssertEqual(asked, 0, "the same query never passes views on")
        XCTAssertEqual(slots.line(for: b)?.slot, rowSlots(all)[1])
        XCTAssertFalse(rowSlots(all).contains(rowSlots(same)[1]), "a task new to the list has a new view")
        XCTAssertEqual(headingSlots(same), [headingSlots(all)[0]], "a day keeps its heading's view")

        // A new query, interchangeable rows: its rows take the views in order.
        let found = lines([TasksDoneDay(id: yesterday, title: "Yesterday", rows: [doneRow(e, "E"), doneRow(c, "C"), doneRow(a, "A")])], "e", true)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(Array(rowSlots(found).prefix(2)), rowSlots(same), "the last query's views, in order")
        XCTAssertFalse(rowSlots(same).contains(rowSlots(found)[2]), "a line past them gets a new view")
        XCTAssertEqual(headingSlots(found), headingSlots(same))
        XCTAssertEqual(slots.line(for: e)?.slot, rowSlots(found)[0])
        XCTAssertNil(slots.line(for: b), "a task no longer listed has no line to scroll to")

        // A new query while a row holds something: each task keeps or gets its own view.
        let held = lines([TasksDoneDay(id: yesterday, title: "Yesterday", rows: [doneRow(c, "C"), doneRow(b, "B")])], "", false)
        XCTAssertEqual(asked, 2)
        XCTAssertEqual(rowSlots(held)[0], slots.line(for: c)?.slot)
        XCTAssertEqual(rowSlots(held)[0], rowSlots(found)[1], "C keeps the view that drew it")
        XCTAssertFalse(rowSlots(found).contains(rowSlots(held)[1]), "B, gone and back, gets a new view")
        XCTAssertEqual(Set(held.map(\.id)).count, held.count)
    }

    /// A cell that draws another task moves its controls' frames to that
    /// task, and takes nothing from a task another cell reported since
    /// (rows trading places, in either order).
    func testControlFramesFollowTheCellThatReportedThem() {
        let session = TasksDragSession()
        let first = TasksCellReports(), second = TasksCellReports()
        let x = TasksRowID(tab: .done, id: UUID()), a = TasksRowID(tab: .done, id: UUID()), c = TasksRowID(tab: .done, id: UUID())
        first.controls = [CGRect(x: 1, y: 1, width: 1, height: 1)]
        second.controls = [CGRect(x: 2, y: 2, width: 2, height: 2)]
        // `first` drew X, `second` drew A; now `first` draws A and `second` draws C.
        for order in [true, false] {
            session.setControlFrames(first.controls!, for: x, from: first)
            session.setControlFrames(second.controls!, for: a, from: second)
            session.controlFrames[c] = nil
            if order {
                session.moveControlFrames(from: x, to: a, of: first)
                session.moveControlFrames(from: a, to: c, of: second)
            } else {
                session.moveControlFrames(from: a, to: c, of: second)
                session.moveControlFrames(from: x, to: a, of: first)
            }
            XCTAssertNil(session.controlFrames[x], "order \(order)")
            XCTAssertEqual(session.controlFrames[a], first.controls, "order \(order)")
            XCTAssertEqual(session.controlFrames[c], second.controls, "order \(order)")
        }
    }

    /// The rows' frames (right-click, drag-out, reveal) follow a new Done
    /// query's rows when they are drawn by the last query's views: each
    /// listed task has its own frame, in list order, and no task the list
    /// no longer shows keeps one.
    func testANewDoneQueryKeepsEveryRowFrameWithItsTask() throws {
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        hosted.model.select(tab: .done)
        hosted.model.showPagerPage(animated: false)
        hosted.spin(0.6)
        func check(_ label: String) {
            hosted.window.contentView?.layoutSubtreeIfNeeded()
            hosted.spin(0.2)
            let shown = hosted.model.doneDays().flatMap { $0.rows.map(\.id) }
            let framed = hosted.pointer.frames.filter { $0.key.tab == .done }
            XCTAssertFalse(shown.isEmpty, label)
            XCTAssertEqual(Set(framed.keys.map(\.id)), Set(shown), label)
            let tops = shown.compactMap { framed[TasksRowID(tab: .done, id: $0)]?.minY }
            XCTAssertEqual(tops, tops.sorted(), label)
            XCTAssertEqual(Set(tops).count, tops.count, "\(label): one frame a row")
        }
        check("all")
        for query in ["Renew", "a", "Pay rent", "an", ""] {
            hosted.model.typeDoneSearch(query)
            hosted.model.flushDoneSearchInput()
            check(query.isEmpty ? "all again" : query)
        }
    }
    #endif
}

@MainActor
extension TasksRound6Tests {
    #if !ATTIC_GENERATED_TESTS
    func testFix18QueuedControlFocusFromOldTabMustNotReachSharedPlus() async throws {
        let store = try makeTestStore()
        let model = TasksPageModel(library: AtticLibrary(tasks: store))
        let destination = TasksTabTarget()
        let requests = AtticFocusRequests()
        var delivered: [TasksTab] = []
        let observer = requests.requests.sink { asked in
            if asked.base is PanelPlusFocusID { delivered.append(model.tab) }
        }
        defer { observer.cancel() }

        // queueControlFocus enqueues onto the main dispatch queue. A fixed
        // run-loop spin does not prove that the queued handoff was evaluated.
        // The barrier runs after that handoff (including one rejected by its
        // guards), so both the positive and negative assertions are definite.
        // The barrier is the event itself: main-queue blocks run in order, so
        // resuming from one proves the earlier handoff ran. A wall-clock
        // timeout here only measured how busy a shared runner was.
        func drainFocusQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        destination.request(.plus)
        destination.queueControlFocus(PanelPlusFocusID(), for: .plus, in: .now, model: model, requests: requests)
        await drainFocusQueue()
        XCTAssertEqual(delivered, [.now], "a current Tab handoff still reaches the Plus button")
        delivered.removeAll()

        destination.request(.plus)
        destination.queueControlFocus(PanelPlusFocusID(), for: .plus, in: .now, model: model, requests: requests)
        model.select(tab: .done)
        await drainFocusQueue()
        XCTAssertEqual(model.tab, .done)
        XCTAssertTrue(delivered.isEmpty, "the old Tab request must not focus the shared Plus on Done")

        destination.request(.plus)
        destination.queueControlFocus(PanelPlusFocusID(), for: .plus, in: .done, model: model, requests: requests)
        destination.cancel()
        await drainFocusQueue()
        XCTAssertTrue(delivered.isEmpty, "a newer focus move also supersedes a queued handoff")
    }
    #endif
}

/// The Tasks page with the demo tasks in a window off screen, as the panel
/// hosts it, driven with real mouse events.
@MainActor
final class Hosted {
    let store: TaskStore
    let model: TasksPageModel
    let page: TasksPage
    let window: NSPanel
    let height: CGFloat
    /// The page's live pointer (round 12): its rows' frames.
    let pointer = TasksPointer()

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        // SCRATCH KB_TRACE (never merge): every request for the keyboard, who made it.
        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            guard Hosted.kbTrace != nil else { return super.makeFirstResponder(responder) }
            let before = Hosted.kbDescribe(firstResponder, self)
            let result = super.makeFirstResponder(responder)
            Hosted.kbLog("mFR ask=\(Hosted.kbDescribe(responder, self)) from=\(before) result=\(result) now=\(Hosted.kbDescribe(firstResponder, self))", stack: true)
            return result
        }
    }

    // SCRATCH KB_TRACE (never merge).
    static var kbTrace: String?
    static var kbStacks = true
    static var kbStart = Date()
    static var kbObservation: NSKeyValueObservation?
    static func kbDescribe(_ responder: NSResponder?, _ window: NSWindow?) -> String {
        guard let responder else { return "nil" }
        if responder === window { return "WINDOW" }
        if let host = responder as? KeptContentHostingView { return "KeptHost(\(Unmanaged.passUnretained(host).toOpaque()) interactive=\(host.isInteractive))" }
        if let view = responder as? NSView {
            let host = KeptContentHostingView.enclosing(view)
            return "\(type(of: view))(id=\(view.accessibilityIdentifier()) host=\(host.map { "\(Unmanaged.passUnretained($0).toOpaque()) interactive=\($0.isInteractive)" } ?? "none") inWindow=\(view.window != nil))"
        }
        return String(describing: type(of: responder))
    }
    static func kbLog(_ message: String, stack: Bool = false) {
        guard let name = kbTrace else { return }
        let t = String(format: "%.4f", Date().timeIntervalSince(kbStart))
        print("KB_TRACE \(name) t=\(t) ev=\(NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "nil") \(message)")
        if stack, kbStacks {
            for (index, frame) in Thread.callStackSymbols.dropFirst(2).prefix(45).enumerated() {
                print("KB_STACK \(name) \(index) \(frame)")
            }
        }
    }
    func kbBegin(_ name: String) {
        Hosted.kbTrace = name
        Hosted.kbStart = Date()
        KeptContentHostingView.kbTraceForScratch = { Hosted.kbLog($0, stack: $1) }
        let window = window
        Hosted.kbObservation = window.observe(\.firstResponder, options: [.old, .new]) { _, change in
            Hosted.kbLog("KVO old=\(Hosted.kbDescribe(change.oldValue ?? nil, window)) new=\(Hosted.kbDescribe(change.newValue ?? nil, window))", stack: true)
        }
        Hosted.kbLog("begin responder=\(Hosted.kbDescribe(window.firstResponder, window)) key=\(window.isKeyWindow)")
    }
    func kbEnd() {
        Hosted.kbLog("end responder=\(Hosted.kbDescribe(window.firstResponder, window)) key=\(window.isKeyWindow) focus=\(model.keyboardFocus.map { "page=\($0.page) id=\($0.id)" } ?? "nil")")
        Hosted.kbObservation = nil
        Hosted.kbTrace = nil
        KeptContentHostingView.kbTraceForScratch = nil
    }

    /// The add bar's focus, as the panel holds it (the preview opens with
    /// the bar focused).
    final class Focus { var addBar = false }
    let focus = Focus()

    init(height: CGFloat, addBarFocused: Bool = false, long: Bool = false, keyWindow: Bool = true,
         chrome: TasksPageChrome = TasksPageChrome(), services: TasksPageServices = TasksPageServices(),
         design: AtticDesignContext = AtticDesignContext(mode: .light),
         composerIsOpen: (() -> Bool)? = nil, memory: TasksPageMemory? = nil, warms: Bool = true,
         atticPanel: Bool = false, followsWindow: Bool = false,
         seed: ((ModelContainer) throws -> Void)? = nil) throws {
        focus.addBar = addBarFocused
        self.height = height
        let container = try PersistenceController.makeContainer(inMemory: true, cloudSyncEnabled: false)
        // `seed`: a test's own tasks in place of the demo's.
        if let seed { try seed(container) } else { try TasksPagePreview.seedDemo(in: container, long: long) }
        store = TaskStore(container: container)
        model = TasksPageModel(library: AtticLibrary(tasks: store), services: services, memory: memory)
        model.pagerSwipe.motion.warms = warms
        let size = CGSize(width: AtticLayout.panelSize.width, height: height)
        let focus = focus
        page = TasksPage(model: model, store: store, layout: PanelPageLayout(cornerSize: 52, panelSize: size),
                         addBarFocused: Binding(get: { focus.addBar }, set: { focus.addBar = $0 }),
                         chrome: chrome, pointer: pointer)
        // `atticPanel`: the app's own panel, for rules that live in its
        // keyboard function (HB-09).
        let frame = CGRect(origin: CGPoint(x: -4_000, y: -4_000), size: size)
        window = atticPanel
            ? AtticPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            : Panel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let route = composerIsOpen.map { isOpen in
            PanelComposerRoute(open: { _, _ in }, isOpen: isOpen)
        }
        let root = page
            .environment(\.panelComposer, route)
            .atticDesign(design)
        if followsWindow {
            // The page takes the window's size, as the panel's does, so a
            // window resize reaches the pager and every tab's host.
            let host = NSHostingView(rootView: root.frame(maxWidth: .infinity, maxHeight: .infinity))
            host.sizingOptions = []
            window.contentView = host
        } else {
            window.contentView = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
        }
        window.orderFront(nil)
        if keyWindow { window.makeKey() }
        spin(1)
    }

    func close() { window.close() }

    /// Delivers what is queued through the app, as a real event comes; a
    /// bounded number, so a source that keeps posting can never hang the
    /// run (round 7's CI hang).
    static func pumpEvents(limit: Int = 64) {
        var count = 0
        while count < limit, let next = NSApp.nextEvent(matching: .any, until: Date(), inMode: .default, dequeue: true) {
            NSApp.sendEvent(next)
            count += 1
        }
    }

    func spin(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        // Every settle checks the page's row states (slice 1b's oracle).
        model.checkRowStates()
    }

    /// Selects a tab the way a tab click does (with its slide) and waits
    /// for the pager to settle.
    func go(to tab: TasksTab) {
        withAnimation(AtticMotionPreset.slide.animation(reduceMotion: false)) { model.select(tab: tab) }
        spin(1.2)
    }

    /// The page the pager shows (round 9: its position, once it has
    /// settled on a whole page), and only if exactly one list is drawn in
    /// the window (the others lie beside it, off the page).
    func shownPage() -> Int? {
        let position = model.pagerSwipe.motion.position
        guard position == position.rounded(), let content = window.contentView else { return nil }
        // AppKit views take their SwiftUI place on the next layout pass,
        // which an off-screen test window does not always run by itself.
        content.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let onPage = lists(in: content).filter { list in
            let frame = list.convert(list.bounds, to: nil)
            return frame.height > content.bounds.height / 2 && frame.minX > -1 && frame.minX < content.bounds.width / 2
        }
        return onPage.count == 1 ? Int(position) : nil
    }

    /// The vertical lists (each page's scroll view).
    func lists(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { lists(in: $0) }
    }

    /// A key press through the app's queue (key equivalents included).
    func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers,
                                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                         context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                         isARepeat: false, keyCode: keyCode)!
            NSApp.postEvent(event, atStart: false)
            Hosted.pumpEvents()
        }
        spin(0.4)
    }

    /// Key presses queued together and delivered at once, as fast typing
    /// arrives (no pause for the search field to take the keyboard).
    func typeQuickly(_ text: String, keyCodes: [Character: UInt16]) {
        for character in text {
            let characters = String(character)
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCodes[character] ?? 0)!
                NSApp.postEvent(event, atStart: false)
            }
        }
        Hosted.pumpEvents()
        spin(0.6)
    }

    /// The keyboard is in a plain text field (the search), not the add bar.
    var searchHasKeyboard: Bool {
        (window.firstResponder as? NSTextView)?.isFieldEditor == true
    }

    /// A plain text field (the search) is in the page.
    var searchFieldShown: Bool {
        func find(_ view: NSView) -> Bool {
            if view is NSTextField, (view as? NSTextField)?.isEditable == true { return true }
            return view.subviews.contains(where: find)
        }
        return window.contentView.map(find) ?? false
    }

    func click(y: CGFloat, x: CGFloat = 110, modifiers: NSEvent.ModifierFlags = []) {
        let point = CGPoint(x: x, y: height - y)
        // Through the app's queue, as a real click comes (the page reads
        // the click's modifiers from `NSApp.currentEvent`), the press and
        // the release queued together: a view that tracks the mouse from its
        // press (a text field) reads the release from the queue itself, so
        // it must be there already (round 7's CI hang: a click into the
        // search field waited for a release that was never posted).
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
            NSApp.postEvent(event, atStart: false)
        }
        Hosted.pumpEvents()
        spin(0.09)
    }

    /// A real secondary click (press and release) at `y` from the top, through
    /// the app's queue as `click` posts a primary one.
    func rightClick(y: CGFloat, x: CGFloat = 110) {
        let point = CGPoint(x: x, y: height - y)
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 2, clickCount: 1, pressure: type == .rightMouseDown ? 1 : 0)!
            NSApp.postEvent(event, atStart: false)
        }
        Hosted.pumpEvents()
        spin(0.09)
    }

    /// Where a plain click selects each row: the first point (top down)
    /// that selects it, over the list's height above the add bar.
    func rowPlaces() -> [String: CGFloat] {
        var places: [String: CGFloat] = [:]
        let titles = Dictionary(model.doneDays().flatMap(\.rows).map { ($0.id, $0.model.title) }, uniquingKeysWith: { a, _ in a })
        var y: CGFloat = 60
        let bottom = height - TasksViewport.bottomMargin(bottomInset: AtticSpacing.panelMargin) - 4
        while y < bottom {
            model.clearSelection()
            spin(0.02)
            click(y: y)
            if model.selection.count == 1, let id = model.selection.first, let title = titles[id], places[title] == nil {
                places[title] = y + 4
            }
            y += 8
        }
        model.clearSelection()
        return places
    }
}

/// Round 6: the strip shows picked values (owner item 18), typed pieces
/// look like option H (item 15), Low leaves the menus (item 19).
@MainActor
final class TasksRound6ComposerTests: XCTestCase {
    private let clock = MutableNow(Date(timeIntervalSince1970: 1_790_000_000))
    private var store: TaskStore!
    private var model: TasksPageModel!
    /// Not live: the page's edits apply to the draft as typing would.
    private let editor = AtticTokenFieldEditor()

    override func setUp() async throws {
        store = try makeTestStore(now: { [clock] in clock.value })
        let library = AtticLibrary(tasks: store, now: { [clock] in clock.value })
        model = TasksPageModel(library: library, services: TasksPageServices(
            now: { [clock] in clock.value },
            calendar: { Calendar(identifier: .gregorian) },
            locale: Locale(identifier: "en_GB")
        ))
    }

    override func tearDown() {
        model = nil
        store = nil
    }

    private func day(_ raw: String) -> DueDay { DueDay(rawValue: raw)! }
    private var parts: TaskAddBarText.Parts { model.addBar.parts(parser: model.parser) }

    private func draft(_ text: String) {
        model.addBarState.clearDraft()
        model.addBar = TaskAddBarText(text: text)
        model.addBarCaret = (text as NSString).length
    }

    // MARK: Picks sit on the buttons

    #if !ATTIC_GENERATED_TESTS
    func testAPickNeverTouchesTheTextAndPickingAgainReplacesIt() {
        draft("Pay rent")
        model.pickDate(day("2026-10-01"), editor: editor)
        XCTAssertEqual(model.addBar.text, "Pay rent", "picking never inserts text")
        XCTAssertEqual(parts.dueDay, day("2026-10-01"))
        model.pickDate(day("2026-10-05"), editor: editor)
        XCTAssertEqual(parts.dueDay, day("2026-10-05"), "picking again replaces the value")
        model.pickPriority(.high, editor: editor)
        model.pickPriority(.medium, editor: editor)
        XCTAssertEqual(parts.priority, .medium)
        model.pickPriority(.none, editor: editor)
        XCTAssertNil(parts.priority, "No Priority clears it")
        XCTAssertEqual(model.addBar.text, "Pay rent")
    }

    /// A pick while a typed date or priority exists replaces it: the typed
    /// words leave the text (with one space), as one undo step.
    func testAPickReplacesTheTypedPieceAsOneUndoStep() {
        draft("Pay rent tomorrow #home !")
        XCTAssertEqual(parts.priority, .medium)
        model.pickDate(day("2026-10-09"), editor: editor)
        XCTAssertEqual(model.addBar.text, "Pay rent #home !")
        XCTAssertEqual(parts.dueDay, day("2026-10-09"))
        model.pickPriority(.high, editor: editor)
        XCTAssertEqual(model.addBar.text, "Pay rent #home")
        XCTAssertEqual(parts.priority, .high)
        XCTAssertEqual(parts.tags, ["home"], "the other typed pieces stay")
        // One ⌘Z each: the priority pick (and its words), then the date's.
        XCTAssertEqual(model.addBarState.undoDraft()?.text, "Pay rent #home !")
        XCTAssertEqual(parts.priority, .medium)
        XCTAssertEqual(parts.dueDay, day("2026-10-09"))
        XCTAssertEqual(model.addBarState.undoDraft()?.text, "Pay rent tomorrow #home !")
        XCTAssertNotEqual(parts.dueDay, day("2026-10-09"), "the typed date is back")
        XCTAssertEqual(model.addBarState.redoDraft()?.text, "Pay rent #home !")
        XCTAssertEqual(parts.dueDay, day("2026-10-09"))
    }

    func testTagsTickAndUntickTypedOrPicked() {
        draft("Pay rent #home")
        XCTAssertEqual(model.composerTagState("home"), .on)
        XCTAssertEqual(model.composerTagChoices.first, "home", "the draft's tags first")
        model.toggleComposerTag("work", editor: editor)
        XCTAssertEqual(parts.tags, ["home", "work"])
        XCTAssertEqual(model.addBar.text, "Pay rent #home")
        XCTAssertEqual(TasksComposerValues.tags(parts.tags)?.text, "#home +1")
        XCTAssertEqual(TasksComposerValues.tags(parts.tags)?.spoken, "home and 1 more")
        model.toggleComposerTag("#HOME", editor: editor)
        XCTAssertEqual(model.addBar.text, "Pay rent", "a typed tag unticked leaves the text")
        XCTAssertEqual(parts.tags, ["work"])
        model.toggleComposerTag("work", editor: editor)
        XCTAssertEqual(parts.tags, [])
        XCTAssertNil(TasksComposerValues.tags([]))
    }

    /// × clears the button's value, typed pieces of its kind included.
    func testClearTakesTypedAndPickedValues() {
        draft("Call mom fri #family !! #home")
        model.toggleComposerTag("work", editor: editor)
        model.clearComposer(.tags, editor: editor)
        XCTAssertEqual(parts.tags, [])
        XCTAssertEqual(model.addBar.text, "Call mom fri !!")
        model.clearComposer(.priority, editor: editor)
        XCTAssertEqual(model.addBar.text, "Call mom fri")
        model.clearComposer(.date, editor: editor)
        XCTAssertEqual(model.addBar.text, "Call mom")
        XCTAssertNil(parts.dueDay)
        let steps = model.addBarState.history.undoStack.count
        model.clearComposer(.date, editor: editor)
        XCTAssertEqual(model.addBarState.history.undoStack.count, steps, "clearing nothing is no step")
    }

    /// The buttons show what the new task gets, and it gets it.
    func testTheTaskGetsWhatTheButtonsShow() throws {
        draft("Pay rent #home")
        model.pickDate(day("2026-10-01"), editor: editor)
        model.pickPriority(.high, editor: editor)
        model.toggleComposerTag("bills", editor: editor)
        XCTAssertEqual(model.dueText(day("2026-10-01")), "1 Oct", "the words a row shows for that day")
        XCTAssertEqual(TasksComposerValues.priority(parts.priority)?.text, "!!")
        XCTAssertEqual(TasksComposerValues.priority(parts.priority)?.ink, .priorityMark)
        XCTAssertEqual(TasksComposerValues.priority(.medium)?.ink, .helper)
        let id = try XCTUnwrap(model.submitAddBar())
        let task = try XCTUnwrap(store.task(withID: id))
        XCTAssertEqual(task.title, "Pay rent")
        XCTAssertEqual(task.dueDay, day("2026-10-01"))
        XCTAssertEqual(task.priority, .high)
        XCTAssertEqual(Set(task.tags), ["home", "bills"])
        XCTAssertEqual(model.addBar, TaskAddBarText(), "the draft and its picks are gone")
    }

    /// A date or priority typed after a pick replaces it (the latest wins).
    func testATypedPieceAfterAPickReplacesIt() {
        draft("Pay rent")
        model.pickDate(day("2026-10-01"), editor: editor)
        model.pickPriority(.high, editor: editor)
        var text = model.addBar
        text.text = "Pay rent fri ! "
        XCTAssertTrue(text.typedReplacesPicks(parser: model.parser, caret: 15))
        XCTAssertNil(text.picked.day)
        XCTAssertNil(text.picked.priority)
        XCTAssertEqual(text.parts(parser: model.parser).priority, .medium)
        XCTAssertFalse(text.typedReplacesPicks(parser: model.parser, caret: 15), "nothing left to replace")
    }

    // MARK: Typed pieces (option H)

    func testTypedPiecesDrawByKind() {
        let text = TaskAddBarText(text: "Pay rent tomorrow #home ! and !!")
        let kinds = text.tokenChips(parser: model.parser, caret: nil).map(\.kind)
        XCTAssertEqual(kinds.first, .date)
        XCTAssertTrue(kinds.contains(.piece))
        let chips = text.tokenChips(parser: model.parser, caret: nil)
        XCTAssertEqual(chips.map(\.range), text.chips(parser: model.parser, caret: nil))
    }

    /// The field draws a date's icon in room kerned before it, fading in;
    /// the text stays exactly as typed, `!!` in High's orange.
    func testTheFieldKeepsRoomForADatesIcon() throws {
        let view = AtticTokenFieldView(frame: NSRect(x: 0, y: 0, width: 280, height: 20))
        view.apply(style: .init(font: AtticTextStyle.listBody.nsFont, text: .black, piece: .gray, high: .orange,
                                caret: .black, reduceMotion: false))
        view.textView.string = "Pay rent fri !!"
        view.setChips([AtticTokenChip(range: NSRange(location: 9, length: 3), kind: .date),
                       AtticTokenChip(range: NSRange(location: 13, length: 2), kind: .high)])
        let storage = try XCTUnwrap(view.textView.textStorage)
        XCTAssertEqual(storage.string, "Pay rent fri !!", "no character is added")
        RunLoop.current.run(until: Date().addingTimeInterval(AtticTokenFieldMetrics.iconFade + 0.2))
        let kern = try XCTUnwrap(storage.attribute(.kern, at: 8, effectiveRange: nil) as? CGFloat)
        XCTAssertEqual(kern, AtticChipLayoutManager.iconRoom, accuracy: 0.01, "the room is open once the fade ends")
        XCTAssertEqual(storage.attribute(.atticDateIcon, at: 9, effectiveRange: nil) as? CGFloat, 1)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 13, effectiveRange: nil) as? NSColor, .orange)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? NSColor, .gray)
        XCTAssertEqual(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .black)
        // A date at the start opens its room with the line's indent.
        view.textView.string = "fri call"
        view.setChips([AtticTokenChip(range: NSRange(location: 0, length: 3), kind: .date)])
        let paragraph = storage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertNotNil(paragraph)
    }

    // MARK: Low priority (owner item 19)

    /// Follow-up part 2 (option A) lifts round 7's rule: Low has its grey
    /// ↓ now, so every priority menu offers all four.
    func testEveryPriorityIsOffered() {
        XCTAssertEqual(TaskPriority.choices, [.none, .low, .medium, .high])
        XCTAssertEqual(TaskPriority.none.pickerTitle, "No Priority")
    }
    #endif
}

/// Round 6: the Done search on the tabs line (owner item 17).
@MainActor
final class TasksRound6SearchTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func model(logging titles: [String], duplicate: String? = nil) throws -> (TaskStore, TasksPageModel) {
        let store = try makeTestStore(now: { [base] in base })
        let context = ModelContext(store.container)
        for (index, title) in titles.enumerated() {
            let id = UUID()
            let copies = title == duplicate ? 2 : 1
            for _ in 0..<copies {
                let item = TaskItem(id: id, title: title, status: .done, createdAt: base,
                                    updatedAt: base, completedAt: base.addingTimeInterval(-Double(index + 1) * 3_600))
                item.doneLoggedAt = base
                item.listOrderVersion = TaskItem.currentListOrderVersion
                context.insert(item)
            }
        }
        try context.save()
        store.refresh()
        let model = TasksPageModel(library: AtticLibrary(tasks: store, now: { [base] in base }), services: TasksPageServices(
            now: { [base] in base }, calendar: { Calendar(identifier: .gregorian) }, locale: Locale(identifier: "en_GB")))
        return (store, model)
    }

    /// "N of M done tasks": matches of all, each task once however many
    /// copies it has; nothing without a search.
    #if !ATTIC_GENERATED_TESTS
    func testTheSearchCountsMatchesOfAllDoneTasksOnce() throws {
        let (_, model) = try model(logging: ["Send invoice", "Pay invoice", "Call the bank", "Renew passport"], duplicate: "Pay invoice")
        model.select(tab: .done)
        XCTAssertNil(model.doneSearchCount())
        model.doneSearch = "INVOICE"
        let count = try XCTUnwrap(model.doneSearchCount())
        XCTAssertEqual(count.matches, 2)
        XCTAssertEqual(count.total, 4)
        model.doneSearch = "zzz"
        XCTAssertEqual(model.doneSearchCount()?.matches, 0)
    }

    /// The results mark where the search matched.
    func testResultsHighlightTheMatch() throws {
        let (_, model) = try model(logging: ["Send invoice", "Invoice the café"])
        model.select(tab: .done)
        model.doneSearch = "invoice"
        model.loadDoneLogIfNeeded()
        let rows = model.doneDays().flatMap(\.rows)
        XCTAssertEqual(rows.count, 2)
        for row in rows {
            XCTAssertEqual(row.model.titleMatch, "invoice")
            let ranges = row.model.titleMatchRanges
            XCTAssertEqual(ranges.count, 1)
            XCTAssertEqual(row.model.title[ranges[0]].lowercased(), "invoice")
        }
        var model2 = AtticTaskRowModel(title: "Cafe café CAFÉ")
        model2.titleMatch = "cafe"
        XCTAssertEqual(model2.titleMatchRanges.count, 3, "case and accents ignored, as the search reads")
        model.doneSearch = ""
        XCTAssertTrue(model.doneDays().flatMap(\.rows).allSatisfy { $0.model.titleMatch == nil }, "no search, no marks")
    }

    /// Typing on the Done page starts a search with printable keys only:
    /// never Space (it completes), Return, Tab or the arrow keys.
    func testOnlyPrintableKeysStartASearch() {
        XCTAssertTrue(TasksPage.startsSearch("i"))
        XCTAssertTrue(TasksPage.startsSearch("I"))
        XCTAssertTrue(TasksPage.startsSearch("é"))
        XCTAssertTrue(TasksPage.startsSearch("#"))
        XCTAssertFalse(TasksPage.startsSearch(" "))
        XCTAssertFalse(TasksPage.startsSearch("\r"))
        XCTAssertFalse(TasksPage.startsSearch("\t"))
        XCTAssertFalse(TasksPage.startsSearch("\u{1B}"), "Esc")
        XCTAssertFalse(TasksPage.startsSearch("\u{7F}"), "Delete")
        XCTAssertFalse(TasksPage.startsSearch("\u{F700}"), "↑")
        XCTAssertFalse(TasksPage.startsSearch("ab"))
        XCTAssertFalse(TasksPage.startsSearch(""))
    }
    #endif
}

/// The Tasks page's key handler and the environment below it (board
/// SPEED-KEPTHOST-ENV-REROOT; the lead, LOG 24 Nov 06:36). A handler that
/// is a new value on every body pass made `.onKeyPress` write a new
/// environment below it each time, with the same contents, and every view
/// down to the tabs' kept hosts took it as a change.
@MainActor
final class TasksPageKeyHandlerTests: XCTestCase {
    // One lane only (Scripts/generated_test_routes.json routes this file).
    #if !ATTIC_GENERATED_TESTS
    /// A composer route the test can swap after the page is up, as the
    /// panel's would change.
    final class ComposerSwitch: ObservableObject {
        @Published var route: PanelComposerRoute?
    }

    private struct Switched: View {
        @ObservedObject var composer: ComposerSwitch
        let page: TasksPage
        var body: some View { page.environment(\.panelComposer, composer.route) }
    }

    private final class KeyPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    func testAPagePassWithNothingChangedKeepsTheEnvironmentBelowItsKeyHandler() throws {
        let hosted = try Hosted(height: 520)
        defer { hosted.close() }
        let runs = TasksPageRenderProbe.bodyRuns
        let environments = TasksPageRenderProbe.environmentsBelowKeys
        for pass in 1...5 {
            hosted.model.objectWillChange.send()
            waitForTestOperation("page pass \(pass)") { TasksPageRenderProbe.bodyRuns - runs >= pass }
        }
        let passes = TasksPageRenderProbe.bodyRuns - runs
        let below = TasksPageRenderProbe.environmentsBelowKeys - environments
        print("TASKS_KEYS page_passes=\(passes) environments_below_keys=\(below)")
        XCTAssertGreaterThanOrEqual(passes, 5, "harness: the page's body ran on each send")
        XCTAssertEqual(below, 0, "a page pass with nothing changed wrote a new environment below the key handler")
    }

    /// The box takes each pass's page: once the composer card is open, the
    /// page's keys stand down, and they come back when it closes. This
    /// covers a value the page holds by copy (an environment value); the
    /// page's other copied inputs (`layout`, `chrome`, the add bar's
    /// binding, `design`, the tag colouring) take the same route, and its
    /// `@State`, `@FocusState` and model are read live through references.
    func testTheKeyHandlerActsOnThePageAsItIsNow() throws {
        try requireKeyWindowTests()
        let container = try PersistenceController.makeContainer(inMemory: true, cloudSyncEnabled: false)
        try TasksPagePreview.seedDemo(in: container, long: false)
        let store = TaskStore(container: container)
        let model = TasksPageModel(library: AtticLibrary(tasks: store), services: TasksPageServices())
        let size = CGSize(width: AtticLayout.panelSize.width, height: 520)
        var addBar = false
        let page = TasksPage(model: model, store: store, layout: PanelPageLayout(cornerSize: 52, panelSize: size),
                             addBarFocused: Binding(get: { addBar }, set: { addBar = $0 }),
                             chrome: TasksPageChrome(), pointer: TasksPointer())
        let composer = ComposerSwitch()
        let window = KeyPanel(contentRect: CGRect(origin: CGPoint(x: -4_000, y: -4_000), size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let runs = TasksPageRenderProbe.bodyRuns
        window.contentView = NSHostingView(rootView: Switched(composer: composer, page: page)
            .atticDesign(AtticDesignContext(mode: .light))
            .frame(width: size.width, height: size.height))
        window.orderFront(nil)
        window.makeKey()
        defer { window.close() }
        // Ready for keys: drawn once, in the key window, and no field holding
        // the keyboard (a field that types keeps every key, `pageKey`).
        waitForTestOperation("the page ready for keys") {
            TasksPageRenderProbe.bodyRuns > runs && window.isKeyWindow && !AtticTextInput.hasKeyboard && !addBar
        }
        // ↓, waited on until the page's handler has taken it.
        func down() {
            let reached = TasksPageRenderProbe.pageKeys
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
                                             isARepeat: false, keyCode: 125)!
                NSApp.postEvent(event, atStart: false)
                Hosted.pumpEvents()
            }
            waitForTestOperation("↓ reaches the page's handler") { TasksPageRenderProbe.pageKeys > reached }
        }
        // A new composer route, waited on until the page has run with it.
        func swap(to route: PanelComposerRoute?) {
            let before = TasksPageRenderProbe.bodyRuns
            composer.route = route
            waitForTestOperation("the page runs with the new route") { TasksPageRenderProbe.bodyRuns > before }
        }
        // The answer the handler gives, not the selection: the page's first
        // moments may still move the selection on their own.
        down()
        XCTAssertEqual(TasksPageRenderProbe.lastKeyResult, .handled, "harness: ↓ moves the keyboard on the list")

        swap(to: PanelComposerRoute(open: { _, _ in }, isOpen: { true }))
        down()
        XCTAssertEqual(TasksPageRenderProbe.lastKeyResult, .ignored, "with the card open, the page's keys stand down")

        swap(to: nil)
        down()
        XCTAssertEqual(TasksPageRenderProbe.lastKeyResult, .handled, "with the card gone, ↓ is the page's again")
    }

    /// The box holds the page's handler, and the handler a copy of the page,
    /// which holds the box's state: a page that leaves must let go of it, as
    /// its event monitors do (TasksPageEventMonitors), or every Tasks → Notes
    /// → Tasks switch strands a generation of the page's state.
    func testThePageLetsGoOfItsKeyHandlerWhenItLeaves() throws {
        let before = Set(TasksPageKeyHandler.live.allObjects.map(ObjectIdentifier.init))
        let hosted = try Hosted(height: 520)
        let boxes = TasksPageKeyHandler.live.allObjects.filter { !before.contains(ObjectIdentifier($0)) }
        XCTAssertFalse(boxes.isEmpty, "harness: the page made its key box")
        XCTAssertTrue(boxes.contains { $0.handle != nil }, "harness: the page handed its box a handler")
        let left = TasksPageRenderProbe.disappearances
        hosted.window.contentView = nil
        hosted.close()
        waitForTestOperation("the page leaves its window") { TasksPageRenderProbe.disappearances > left }
        XCTAssertTrue(boxes.allSatisfy { $0.handle == nil }, "a page that left still holds a copy of itself through its key box")
    }
    #endif
}
