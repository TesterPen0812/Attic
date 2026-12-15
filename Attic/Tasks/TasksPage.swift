import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

/// What the page tells its host about itself: how tall its bottom controls
/// are (shell notices sit above them) and whether the panel must stay open
/// (someone is typing in it).
struct TasksPageChrome {
    var bottomControlsHeight: (CGFloat) -> Void = { _ in }
    var typingLock: (Bool) -> Void = { _ in }
    /// Edit mode: an editor, a picker or a popover is open. The host holds
    /// the panel open until it closes (then a short grace).
    var editLock: (Bool) -> Void = { _ in }
}

enum TaskDeletionFocus {
    static func next<ID: Hashable>(visible: [ID], deleting ids: [ID]) -> ID? {
        let removed = Set(ids)
        let lastSelectedIndex = visible.indices.last { removed.contains(visible[$0]) } ?? 0
        if let following = visible.indices.first(where: { $0 > lastSelectedIndex && !removed.contains(visible[$0]) }) {
            return visible[following]
        }
        return visible.last { !removed.contains($0) }
    }
}

/// The Tasks page (spec § Tasks, Direction A): the page tabs (Now · Later ·
/// Done) under the header, one list with status circles that complete in
/// one click, "Completed today" after Now's open tasks, the row quick look,
/// the selection bar, and the add bar, which always adds. Built only from
/// the design system. Swiping between the pages follows the trackpad 1:1
/// (a paging scroll view under the tabs), and the list stays lazy.
struct TasksPage: View {
    @ObservedObject var model: TasksPageModel
    @ObservedObject var store: TaskStore
    let layout: PanelPageLayout
    /// The add bar's keyboard focus (the shell's quick capture sets it).
    @Binding var addBarFocused: Bool
    /// A value captured when SwiftUI builds this view. Equality can run
    /// on a display-link thread and must not read a live Binding there.
    private let addBarFocusSnapshot: Bool
    var chrome = TasksPageChrome()

    @Environment(\.atticDesign) private var design
    @Environment(\.atticTagColouring) private var tagColouring
    /// In the panel, "+" opens the shell's card instead of the add bar.
    @Environment(\.panelComposer) private var panelComposer
    /// The shell's shared controls; its tag bar is a stop in the Tab order.
    @Environment(\.panelSharedChrome) private var sharedChrome
    private var tagBarState: PanelTagBarState? { sharedChrome?.tagBar }
    @Environment(\.panelPageTransit) private var panelPageTransit
    @StateObject private var focusTracker = AtticKeyboardFocusTracker()
    /// The subtask lines' and strip buttons' own focus, reached by the
    /// page's Tab order (A10). Not observed.
    @State private var focusRequests = AtticFocusRequests()
    /// The stop Tab last sent the keyboard to, while it settles (not observed).
    @State private var tabTarget = TasksTabTarget()
    /// The lists' keyboard. Each tab owns its own list target, a
    /// `FocusState<Bool>` (`TasksRowFocusOwner`), inside the tab's host
    /// (host-boundary.md §5): a focus state does not reach views in another
    /// hosting view. The page reaches them through this link, and hears
    /// their changes from it.
    @State private var rowFocus = TasksRowFocusLink()
    /// The page's key handler, in a box the page keeps (`TasksPageKeyHandler`).
    @State private var keyHandler = TasksPageKeyHandler()
    /// Each tab's key handler, one box per tab (`TasksTabKeyHandlers`).
    @State private var tabKeyHandlers = TasksTabKeyHandlers()
    /// The row that has the keyboard: the cursor (list-owned-focus.md
    /// §2.2). Setting a row of the tab shown moves the cursor there and
    /// gives that tab's list the keyboard if it lacks it (a move from row
    /// to row writes no focus state); nil clears the cursor and takes the
    /// keyboard from the list. A row of another tab is refused.
    private var focusedRow: AtticRowFocusID? {
        get { model.keyboardFocus }
        nonmutating set {
            if let newValue, newValue.page != model.tab.rawValue { return }
            cursorMoved(newValue)
            rowFocus.setValue(newValue)
        }
    }
    @State private var drag: TasksDrag?
    @State private var fileDropRow: TasksRowID?
    /// Files dragged over the add bar (O17-06): it shows its ring.
    @State private var composerDropTargeted = false
    /// O17-12: the row whose lifted card is out of the panel on a drag:
    /// its place stays empty until the card is home (or dropped), so the
    /// card never flies back over a second copy of itself.
    @State private var dragOutRow: TasksRowID?
    /// A row's date or tag list that is open (owner fix 5 C and D).
    @State private var metaPopover: TasksMetaPopover?
    /// The selection bar's Date or Tags picker (round 10).
    @State private var selectionPicker: SelectionPicker?
    /// The add bar's strip has a picker open.
    @State private var composerPickerOpen = false
    /// "Started tasks stay together" (review 10), while it shows, and
    /// what it says.
    @State private var boundaryHint = false
    @State private var boundaryHintText = String(localized: "Started tasks stay together")
    /// The rows a keyboard or menu reorder just exchanged, held invisible
    /// for a moment so they dissolve into their new places (round 13).
    @State private var reorderFade: Set<UUID> = []
    /// A delete is under way: the rows leave first and the gap closes
    /// `AtticMotionScale.gapCloseDelay` later (Accepted 2026-11-10).
    @State private var rowsLeaving = false
    @State private var boundaryHintTask: Task<Void, Never>?
    /// A Done row the keyboard moved to, to bring into view.
    @State private var doneReveal: TasksPageModel.ScrollRequest?
    /// Where the pointer is and where the rows are (not observed: it
    /// never redraws anything), so a right-click knows its row.
    @State private var pointer: TasksPointer
    /// The drag in progress, outside view state (round 4).
    @State private var dragSession: TasksDragSession
    /// Kept outside SwiftUI's saved state values so stopping a monitor
    /// releases its page-capturing handler before the graph is discarded.
    @State private var eventMonitors = TasksPageEventMonitors()
    /// The add bar's text, edited the way typing does (the strip, suggestions).
    @State private var addBarEditor = AtticTokenFieldEditor()
    /// Each built list's scroll proxy, for `show` (not observed).
    @State private var listProxies = TasksListProxies()
    /// Which view draws each Done line (not observed).
    @State private var doneSlots = TasksDoneSlots()
    /// Whether the search showed on the tabs' line when the page last drew
    /// (not observed), and a redraw for Done's query: the page does not
    /// redraw for an applied Done query (`TasksDoneResults`), so when one
    /// changes whether the search shows (a query applied while the field
    /// has no keyboard: an agent's, or a composition committed as the field
    /// let go), the query watcher asks for one here.
    @State private var drawnSearch = TasksDrawnSearch()
    @State private var searchRedraw = 0

    /// The page's Find field (Done's search, Now's and Later's Find) has
    /// the keyboard.
    @State private var searchFocused = false
    /// The filter button turned the chips row on (the owner's panel design).
    @State private var foldGeneration = 0
    /// The page the search field was opened on: moving to another page
    /// lets it go (each page keeps its own query).
    @State private var searchTab: TasksTab = .done
    /// The View Options button's AppKit view: ⌥⌘V opens its menu there.
    @State private var viewOptionsAnchor = AtticMenuAnchor.Holder()
    /// A person's swipe between the pages (round 9: the page owns the
    /// gesture): the model's, so every navigation route cancels it. Not
    /// observed: only the pages' placement redraws while a swipe moves.
    private var swipe: TasksPagerSwipe { model.pagerSwipe }
    /// The bottom stack's height: the add bar, plus the selection bar, a
    /// paste offer or an error line while they show.
    @State private var bottomControlsHeight: CGFloat = TasksViewport.reservedStack
    /// The bottom stack's measured height, observed only by the viewport's
    /// fade and the notice clearance: a keystroke that shows the strip
    /// redraws those, never the page and its 500 rows (round 4: the first
    /// keystroke's cost). Held in `@State`, not `@StateObject`, so the page
    /// itself does not observe it.
    @State private var bottomStack = TasksBottomStackHeight()

    /// `pointer` is the page's own unless a test hands one in to read the
    /// rows' frames and place a press (round 12).
    init(model: TasksPageModel, store: TaskStore, layout: PanelPageLayout, addBarFocused: Binding<Bool>,
         chrome: TasksPageChrome = TasksPageChrome(), pointer: TasksPointer = TasksPointer(),
         dragSession: TasksDragSession? = nil) {
        self.model = model
        self.store = store
        self.layout = layout
        _addBarFocused = addBarFocused
        addBarFocusSnapshot = addBarFocused.wrappedValue
        self.chrome = chrome
        _pointer = State(initialValue: pointer)
        _dragSession = State(initialValue: dragSession ?? TasksDragSession())
    }

    static let space = NamedCoordinateSpace.named("AtticTasksPage")
    /// Moving the pager changes a page's X in `space`, but does not move its
    /// rows within the page. Measure in this space to avoid a geometry
    /// callback on every follow frame; `TasksPointer` projects on read.
    nonisolated static func slotSpace(_ tab: TasksTab) -> NamedCoordinateSpace {
        TasksPagerSlot.localSpace(TasksTab.allCases.firstIndex(of: tab) ?? 0)
    }
    #if DEBUG
    /// Hosted scroll-frame regression, alongside PanelHeader and AtticAddBar.
    static var tabsEvaluations = 0
    #endif

    /// The row that has the keyboard on the page shown, if any. The focus
    /// state is qualified by page (round 12: a task Now keeps under
    /// "Completed today" and its copy on Done are two rows), so a copy
    /// on another page never answers for it.
    private var focusedID: UUID? {
        focusedRow.flatMap { $0.page == model.tab.rawValue ? $0.id : nil }
    }

    /// Gives the keyboard to `id` on the page shown (nil lets it go).
    private func setFocus(_ id: UUID?) {
        focusedRow = id.map { AtticRowFocusID(page: model.tab.rawValue, id: $0) }
    }

    /// The tabs sit 14 below the header, which moves inward with larger
    /// corners, so the gap under the header stays the same.
    /// The owner's panel design (2026-10-27): no tabs line; the list starts
    /// under the top row (the search has no chips since 2026-10-30).
    private var tabsTop: CGFloat { layout.headerBottom }

    /// Room under the list for the add bar and its margins.
    static let footerZone: CGFloat = AtticControlSize.addBarHeight + AtticSpacing.panelMargin * 2
    private var footerZone: CGFloat { Self.footerZone }
    /// The list clears the add bar by at least 16 pt (visual A); the rest
    /// of the height flexes.

    var body: some View {
        let _ = HangDiag.on ? { HangDiag.log("tasks-body shown=\(model.isPageShown)"); Self._printChanges() }() : ()
        #if DEBUG
        let _ = TasksPageRenderProbe.rendered(model.tab)
        let _ = TasksPageRenderProbe.readHeld(model, list: false)
        #endif
        // The link writes only the tab in use (§5.1, KB-CLAIM-RACE).
        let _ = rowFocus.tabInUse = { [model] in model.tab }
        let _ = rowFocus.cursor = { [model] in model.keyboardFocus }
        // Every pass hands the box this pass's page, so a key never acts on
        // an older one.
        let _ = keyHandler.handle = { press in pageKey(press) }
        let _ = tabKeyHandlers.hand { tab in tabKey(tab) }
        // In three parts (round 10: one chain was too long for the
        // compiler to type-check in time on CI).
        observingModel(observingEdits(frame))
        // ••• wears its dot while a filter is on, the tags too (Accepted
        // 2026-11-13). Outside the equatable content, which a model change
        // alone does not re-evaluate: every change is read once settled.
        .onAppear(perform: syncFilterDot)
        .onReceive(model.objectWillChange.receive(on: DispatchQueue.main)) { _ in syncFilterDot() }
        .atticTagColourOrigin(.page(.tasks))
        // The owner's panel design: every control in its superellipse(1.4)
        // corner (fix round 2: the build drew them round).
        .atticDesignCorners()
    }

    /// The page, its overlays, its keys and its monitors.
    private var frame: some View {
        // A15: each list runs under the controls, visible through the top
        // blur (owner, 2026-10-17) and sharp at the bottom (2026-10-22). The controls retain their page-level layer
        // and hit points; the lifted card stays above both.
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                // Floating controls (owner, 2026-10-14): the rows run on under
                // the controls, into the top variable blur, drawn once for the
                // whole pager. The native soft edge stays off.
                pager
                TasksEdgeBackdrops(top: viewportTop, stack: bottomStack, bottomInset: bottomInset)
            }
            // The Tasks tabs need a local clip, but the whole Tasks page
            // travels through the panel on a cross-page slide. During that
            // travel the inner clip must not cut rows in the middle of the
            // shared glass; its outer rim provides the visible boundary.
            .modifier(TasksPagerWindowClip(transit: panelPageTransit))
            // The controls float over the lists in both, in the page's own
            // layer. Outside the page's clip: on a page switch the top row
            // stays in place while the page slides away (Accepted
            // 2026-11-04), so it is cut by the glass, never by the page.
            tabsBand
            tabs
        }

        // Where a row dragged into another day would land (Adaptive picks),
        // under the lifted card.
        .overlay { TasksDayDropLine(drop: pointer.dayDrop) }
        // A reorder's lifted card, over everything on the page.
        // (A preview's `ATTIC_UI_TEST_LIFT=off` leaves the layer out: an A/B
        // switch.)
        .overlay {
            if AtticPreviewOverrides.current.drawsLiftLayer {
                TasksLiftedCardLayer(lift: pointer.liftedCard) { lift in liftedCardRow(lift) }
            }
        }
        // Files dropped on a row attach to its task (the "Add to page"
        // label shows on the row under them): one destination for the page,
        // which finds the row from the rows' frames.
        .tasksFileDrop(delegate: TasksFileDropDelegate(
            target: { point in fileDropTarget(at: point) },
            canAccept: { content, id in Self.canAcceptDrop(content, onto: id, store: store) },
            setTargeted: { id in
                let row = id.map { TasksRowID(tab: model.tab, id: $0) }
                if fileDropRow != row { fileDropRow = row }
            },
            perform: { content, providers, id in attachDroppedFiles(content, providers, to: id) },
            composer: TasksFileDropDelegate.Composer(
                contains: { point in composerDropZone(contains: point) },
                setTargeted: { on in if composerDropTargeted != on { composerDropTargeted = on } },
                perform: { providers in
                    model.addComposerFiles(providers)
                    if let panelComposer { panelComposer.open(on: .tasks(model.tab)) } else { addBarFocused = true }
                }
            )
        ))
        // The bottom stack owns its whole band (round 7, R4): a row scrolled
        // under the strip, the gaps between its buttons, a selection bar or
        // the add bar is never clicked, right-clicked or dragged through it.
        .overlay(alignment: .bottom) {
            TasksBottomBand(stack: bottomStack, bottomInset: bottomInset)
        }
        .overlay(alignment: .bottom) { bottomControls }
        .coordinateSpace(Self.space)
        .atticKeyboardFocusTracking(focusTracker)
        .environment(\.atticFocusRequests, focusRequests)
        #if DEBUG
        // Counts each environment below the key handler that is new storage
        // (`TasksPageRenderProbe.environmentsBelowKeys`). It captures nothing,
        // so it runs only when the environment it is given changes.
        .transformEnvironment(\.self) { _ in TasksPageRenderProbe.environmentsBelowKeys += 1 }
        #endif
        // The box, not the page: a closure that captures only the box is the
        // same value on every pass, so the modifier writes no new environment
        // below it and every view down to the tabs' hosts keeps its own.
        // Capture exactly one reference: a second capture makes the closure
        // a new value again (TasksPageKeyHandlerTests counts it).
        .onKeyPress(phases: .down) { [keyHandler] press in keyHandler.press(press) }
        .onAppear { pageAppeared() }
        .onDisappear {
            #if DEBUG
            TasksPageRenderProbe.disappearances += 1
            #endif
            cancelTransientState()
            eventMonitors.stop()
            // The handler holds a copy of the page, which holds the box's
            // state: let it go, as the monitors do (TasksPageEventMonitors).
            keyHandler.handle = nil
            tabKeyHandlers.hand { _ in nil }
        }
        // The page's own view, so a press is placed from its event (its
        // window, its location), never from a remembered hover point.
        .background(TasksPointerProbe(pointer: pointer, hoverTop: viewportTop, bottomInset: bottomInset,
                                      bottomStack: bottomStack).accessibilityHidden(true))
        #if DEBUG
        // UI tests read how many drags out began and ended.
        .overlay(alignment: .topLeading) {
            if Self.exposesDragOutState { TasksDragOutStateProbe() }
        }
        #endif
    }

    /// A tab's list target gained or lost the keyboard (each tab's owner
    /// reports it).
    private func listFocusChanged(_ tab: TasksTab, holds: Bool) {
        // A list target gaining the keyboard writes no cursor: the input
        // that moves the cursor writes it (a press, a key, Tab). Least of
        // all on a tab that is not shown: a title editor that resigns
        // after a switch leaves its own tab's list target focused, and no
        // row of the shown tab takes the cursor from that (the lead, LOG
        // 24 Nov 21:28). No Tab reaches a hidden tab's list: its host
        // refuses the keyboard, and the page orders Tab (`TasksTabOrder`).
        // The list let go (a click on a field, a control, the panel): the
        // cursor goes with it, as a row's focus went with the row before.
        if !holds, model.keyboardFocus?.page == tab.rawValue {
            cursorMoved(nil)
        }
    }

    /// The cursor moved (list-owned-focus.md §2.2): the model's copy,
    /// which the rows draw their ring from (deep review P2-04: a lazy
    /// list's cell reading the page's focus read it as it was when the
    /// list was built), with trunk's selection rule (H12-06: an existing
    /// single selection follows a keyboard move, none stays none, a range
    /// stays; later menu or restore selections still win).
    private func cursorMoved(_ focus: AtticRowFocusID?, byMouse: Bool = false) {
        let keyboardDriving = !byMouse && focusTracker.isKeyboardDriving
        model.receiveKeyboardFocus(focus, keyboardDriving: keyboardDriving)
        model.cellUpdates.objectWillChange.send()
        pointer.keyboardRow = focus.flatMap { focus in
            TasksTab(rawValue: focus.page).map { TasksRowID(tab: $0, id: focus.id) }
        }
        // A keyboard move brings its row into view (the list's own reveal
        // read the row's focus before; the cursor is no focus state).
        if let focus, keyboardDriving, focus.page == model.tab.rawValue, model.tab != .done,
           let proxy = listProxies.lists[model.tab] {
            let travel = design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.settle.animation(reduceMotion: false)
            revealRow(focus.id, in: model.tab, proxy: proxy, glides: travel != nil)
        }
        // Done's rows come into view as the keyboard reaches them too.
        guard let id = focus?.id, focus?.page == TasksTab.done.rawValue, model.tab == .done,
              keyboardDriving else { return }
        doneReveal = TasksPageModel.ScrollRequest(id: id, tab: .done)
    }

    /// The keys of `tab`'s list, reached in the tab's host (a key does not
    /// cross to the page's handler in the panel's host): only the tab in
    /// use answers.
    private func tabKey(_ tab: TasksTab) -> (KeyPress) -> KeyPress.Result {
        { press in tab == model.tab && model.isPageShown ? pageKey(press) : .ignored }
    }

    private func syncFilterDot() {
        let filtered = model.tab == .done ? !model.tagPicks.isEmpty : model.filtered(on: model.tab)
        sharedChrome?.setFiltered(filtered, for: .tasks)
    }

    private func pageAppeared() {
        // Back after leaving: the box takes this page again before any key.
        keyHandler.handle = { press in pageKey(press) }
        tabKeyHandlers.hand { tab in tabKey(tab) }
        // Row frames are measured relative to the moving page. Convert to
        // TasksPage.space only when an interaction needs a frame.
        pointer.pageOffset = { [weak motion = swipe.motion, weak swipe] tab in
            guard let motion, let swipe, let index = TasksTab.allCases.firstIndex(of: tab) else { return 0 }
            let page = motion.fadingOut == index ? 0 : motion.place(of: index) - motion.position
            return page * swipe.width
        }
        model.rowPointer = pointer
        // The list's hover answers for the tab shown, through its gate
        // (the tint hold), only while the page is shown in the panel.
        pointer.hoverScope = TasksPointer.hoverScope(model: model) { [listProxies] in listProxies.hoverGate(for: $0) }
        #if DEBUG
        pointer.keyboardControl = { [focusRequests] in focusRequests.current }
        pointer.keyboardControlRequests = focusRequests
        #endif
        model.resetForReveal()
        // The page opens where the tab is, without a slide.
        model.showPagerPage(animated: false)
        // The settle steps on this page's display (round 11).
        swipe.motion.clockView = { [pointer] in pointer.view }
        pointer.follow(swipe.motion)
        // O17-13: a file dropped on a row settles into the row, on its
        // last line at the text column (where its tiles are).
        pointer.dropLandingSlot = { [weak model, weak pointer, $fileDropRow] point in
            guard let model, let pointer, let row = $fileDropRow.wrappedValue, row.tab == model.tab,
                  let frame = pointer.frame(for: row), frame.minY - 1 <= point.y, point.y <= frame.maxY + 1 else { return nil }
            return Self.dropLandingSlot(rowFrame: frame)
        }
        AtticDropLanding.register(pointer)
        swipe.onCancel = { [weak model] in
            // After the navigation that cancelled it has chosen its tab.
            DispatchQueue.main.async { model?.showPagerPage() }
        }
        swipe.onListGestureTaken = { [listProxies] in listProxies.releaseRowHover() }
        chrome.bottomControlsHeight(footerZone)
        // After the first frame: the parser's and the date words' first
        // use (formatters, calendars) happens here, not in the first
        // keystroke (round 4).
        DispatchQueue.main.async { model.warmUpShorthand() }
        #if DEBUG
        // Capture seam (`ATTIC_UI_TEST_TASKS_FILTER=status=inProgress;
        // show=overdueOnly;tags=work,home;match=all`, UI testing only): the
        // Tasks filters set by themselves for hands-off captures.
        if ProcessInfo.processInfo.environment["ATTIC_UI_TESTING"] == "1",
           let spec = ProcessInfo.processInfo.environment["ATTIC_UI_TEST_TASKS_FILTER"] {
            var fields: [String: String] = [:]
            for pair in spec.split(separator: ";") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { fields[parts[0]] = parts[1] }
            }
            var options = model.viewOptions(for: .now)
            if let raw = fields["status"], let status = TasksViewOptions.Status(rawValue: raw) { options.status = status }
            if let raw = fields["show"], let show = TasksViewOptions.Show(rawValue: raw) { options.show = show }
            model.setViewOptions(options, for: .now)
            let tags = (fields["tags"] ?? "").split(separator: ",").map(String.init)
            if !tags.isEmpty {
                model.setTagPicks(TagPicks(tags, match: fields["match"] == "all" ? .all : .any))
            }
        }
        #endif
        #if DEBUG
        // Capture seam (`ATTIC_UI_TEST_META=date|tags`, optionally
        // `@<seconds>`, 2.5 by default): a row's date or tag list opens by
        // itself for hands-off captures and the on-screen performance gate,
        // which also closes it after `ATTIC_UI_TEST_META_CLOSE` seconds.
        let environment = ProcessInfo.processInfo.environment
        if let seam = environment["ATTIC_UI_TEST_META"] {
            let parts = seam.split(separator: "@", maxSplits: 1).map(String.init)
            let kind = parts.first ?? seam
            let delay = parts.count > 1 ? Double(parts[1]) ?? 2.5 : 2.5
            let close = environment["ATTIC_UI_TEST_META_CLOSE"].flatMap(Double.init)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let rows = model.rows(for: model.tab)
                if kind == "date", let row = rows.first(where: { $0.model.due != nil && $0.model.state != .inProgress }) {
                    PerformanceSignposts.noteInput("picker-open date")
                    openMeta(.date, on: row.id)
                } else if kind == "tags", let row = rows.first(where: { !$0.model.tags.isEmpty }) {
                    PerformanceSignposts.noteInput("picker-open tags")
                    openMeta(.tags, on: row.id)
                } else {
                    return
                }
                if let close {
                    DispatchQueue.main.asyncAfter(deadline: .now() + close) {
                        PerformanceSignposts.noteInput("picker-close")
                        metaPopover = nil
                    }
                }
            }
        }
        // Capture seam (`ATTIC_UI_TEST_GROW=task@<seconds>`, preview
        // identity only): the first row's page opens, goes Back, opens and
        // is sent Back 0.12 s in (an interruption), then opens and goes
        // Back once more, 1.6 s apart, for the grow's motion recordings.
        if environment["ATTIC_UI_TESTING"] == "1", AtticPreviewOverrides.isPreviewIdentity(Bundle.main.bundleIdentifier),
           let seam = environment["ATTIC_UI_TEST_GROW"], seam.hasPrefix("task") {
            let delay = seam.split(separator: "@").dropFirst().first.flatMap { Double($0) } ?? 4
            func at(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
                RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in
                    MainActor.assumeIsolated { action() }
                }, forMode: .common)
            }
            let row = environment["ATTIC_UI_TEST_GROW_ROW"].flatMap(Int.init) ?? 0
            var opened: UUID?
            let open: @MainActor () -> Void = {
                let rows = model.rows(for: model.tab)
                guard rows.indices.contains(row) else { return }
                opened = rows[row].id
                AtticGrowTrace.mark("click", style: .grow)
                // As a click on its title would, whoever has the keyboard.
                model.selectOnly(rows[row].id)
                model.services.openTaskNote?(rows[row].id)
            }
            // The page may still be building at an interruption: Back as
            // soon as there is one to press.
            func backSoon(_ tries: Int) {
                guard let opened else { return }
                if let presenter = TaskNotePresenter.open(for: opened) {
                    AtticGrowTrace.mark("click-back", style: .grow)
                    presenter.menus.back()
                    return
                }
                if tries > 0 { at(0.01) { backSoon(tries - 1) } }
            }
            let back: @MainActor () -> Void = { backSoon(30) }
            for (time, action) in [(0.0, open), (1.6, back), (3.2, open), (3.32, back), (4.8, open), (6.4, back)] {
                at(delay + time, action)
            }
        }
        // Capture seam (`ATTIC_UI_TEST_MENU=view|row`, optionally
        // `@<seconds>`, 3 by default; `ATTIC_UI_TESTING=1` in a preview
        // identity only): the view options menu, or the first row's
        // right-click menu, opens by itself, for hands-off captures of a
        // menu card over the panel. `ATTIC_UI_TEST_MENU_CYCLE=<opens>:<hold>:<gap>`
        // instead opens and closes it that many times (open for `hold`
        // seconds, `gap` apart), then once more closed 0.1 s into its
        // opening, for motion recordings.
        if environment["ATTIC_UI_TESTING"] == "1", AtticPreviewOverrides.isPreviewIdentity(Bundle.main.bundleIdentifier),
           let seam = environment["ATTIC_UI_TEST_MENU"] {
            let parts = seam.split(separator: "@", maxSplits: 1).map(String.init)
            let delay = parts.count > 1 ? Double(parts[1]) ?? 3 : 3
            let open: @MainActor () -> Void = {
                if parts.first == "row" {
                    guard let row = model.rows(for: model.tab).first else { return }
                    // It stands in for a right-click, whose press the focus
                    // tracker sees first (a click shows no ring).
                    focusTracker.observe(.rightMouseDown, keyCode: nil)
                    showActions(for: row.id, anchor: nil, tab: model.tab)
                } else {
                    openViewOptions()
                }
            }
            // The menu tracks in its own run loop mode: timers in the common
            // modes still fire while it is open.
            func at(_ seconds: Double, _ action: @escaping @MainActor () -> Void) {
                RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in
                    MainActor.assumeIsolated { action() }
                }, forMode: .common)
            }
            let cycle = (environment["ATTIC_UI_TEST_MENU_CYCLE"] ?? "").split(separator: ":").compactMap { Double($0) }
            if cycle.count == 3 {
                let (count, hold, gap) = (Int(cycle[0]), cycle[1], cycle[2])
                for index in 0...count {
                    let start = delay + Double(index) * (hold + gap)
                    at(start) { open() }
                    at(start + (index == count ? 0.1 : hold)) { AtticGlassMenu.current?.close() }
                }
            } else {
                at(delay) { open() }
                // `ATTIC_UI_TEST_MENU_HIGHLIGHT=<entry>` (an index, or a row's
                // title): light that row, as a hover would.
                if let wanted = environment["ATTIC_UI_TEST_MENU_HIGHLIGHT"] {
                    at(delay + 0.8) {
                        guard let card = AtticGlassMenu.current?.cards.first else { return }
                        let row = Int(wanted) ?? card.entries.firstIndex {
                            if case let .item(command) = $0.kind { command.title == wanted } else { false }
                        }
                        if let row { card.setHighlight(row) }
                    }
                }
            }
        }
        #endif
        if !eventMonitors.isInstalled {
            eventMonitors.add(matching: .keyDown) { event in
                TasksDragCancellation.consumeEscape(event)
                    || findPressed(event) || viewOptionsPressed(event) || searchEscapePressed(event) || searchDownPressed(event)
                    || editorEscapePressed(event) || pageEscapePressed(event) || undoPressed(event) || taskShortcutPressed(event)
                    || tabPressed(event)
                    ? nil : event
            }
            // The pager reads scroll events itself (round 9): a
            // horizontal swipe over the lists is its own, every other
            // scroll goes on to the list (or the panel) untouched.
            eventMonitors.add(matching: .scrollWheel) { [model, pointer, swipe, bottomStack, listProxies] event in
                // Gated before any state is read (round 10): a page that
                // is not shown, or not in this event's visible window,
                // takes nothing, not even a gesture it owned before.
                guard model.isPageShown, let window = pointer.view?.window, window.isVisible,
                      event.window === window else { return event }
                let allowed = Self.pagerTakes(event, pointer: pointer, band: swipe.band,
                                              stackHeight: bottomStack.height, pageShown: model.isPageShown)
                if event.phase == .began { PerformanceSignposts.noteInput("scroll-began") }
                let sample = TasksPagerSwipe.Sample(event)
                let consumed = model.pagerScrolled(sample, allowed: allowed)
                listProxies.apply(TasksScrollerRule.change(phase: sample.phase, momentum: sample.momentum, axis: swipe.axis))
                return consumed ? nil : event
            }
            // Every mouse press: a secondary click or a Control-click
            // binds the menu about to open to its row; any other press
            // ends the last menu's binding (round 4, Astra's final 3).
            eventMonitors.add(matching: [.rightMouseDown, .leftMouseDown]) { event in
                mousePressed(event)
                return event
            }
        }
    }

    /// What the editors, fields and pickers change.
    private func observingEdits<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: addBarFocused) { _, focused in
            updateTypingLock()
            // A field that takes the keyboard takes it from the list: a row
            // left holding focus pulled it back (computer-use bug 2).
            if focused { focusedRow = nil }
            // A draft of only spaces is no draft: the placeholder returns
            // (bug 7).
            // Leaving a bar with no words also lets its strip picks go (round
            // 7: they came back unseen with the next keystroke).
            if !focused, model.addBar.text.trimmingCharacters(in: .whitespaces).isEmpty,
               !model.addBar.text.isEmpty || model.addBar.picked != TaskAddBarText.Picks() {
                model.addBarState.clearDraft()
            }
        }
        .onChange(of: searchFocused) { _, focused in
            updateTypingLock()
            // Into the search, however it got there (the magnifier, ⌘F,
            // typing, or a click back into a search already open): no row
            // stays lit behind it (round 7, R3).
            if focused {
                focusedRow = nil
                if !model.selection.isEmpty { model.clearSelection() }
            }
        }
        // Hidden behind another page, the search lets the keyboard go: its
        // pending focus is cancelled and nothing typed reaches it (R2).
        // Back from a task's page: the anchor row has the keyboard again.
        .onChange(of: model.returnFocusRequest) { _, _ in
            guard let id = model.returnFocusRow else { return }
            DispatchQueue.main.async {
                guard model.isPageShown, visibleIDs().contains(id) else { return }
                if !model.selection.contains(id) { model.selectOnly(id) }
                setFocus(id)
            }
        }
        .onChange(of: model.isPageShown) { _, shown in
            if !shown {
                cancelTransientState()
                if searchFocused { searchFocused = false }
            }
        }
        .onChange(of: composerPickerOpen) { _, _ in updateTypingLock() }
        .onChange(of: metaPopover) { old, new in
            updateTypingLock()
            // Move to Task… closed by Esc or a click outside, its subtask
            // still on the line it was opened from: the keyboard goes back
            // to that line (A8 P3-A8-1: it went nowhere). The dropdown hands
            // AppKit's first responder back to the panel; the line's focus is
            // SwiftUI's own. A choice moves the subtask and the keyboard to
            // its parent itself.
            guard let subtask = Self.subtaskToRefocus(closed: old, now: new), let old else { return }
            DispatchQueue.main.async {
                guard model.isPageShown, model.tab == old.tab, !AtticTextInput.hasKeyboard,
                      model.rows(for: old.tab).contains(where: { $0.id == old.id && $0.subtasks.contains { $0.id == subtask } })
                else { return }
                focusRequests.focus(AtticSubtaskFocusID(id: subtask))
            }
        }
        .onChange(of: selectionPicker) { _, _ in updateTypingLock() }
        // VoiceOver hears how many are selected as the selection grows or
        // shrinks past one (round 10).
        .onChange(of: model.selection.count) { old, new in
            guard new > 1 || old > 1 else { return }
            if new < 2 { selectionPicker = nil }
            AccessibilityNotification.Announcement(new > 1 ? String(localized: "\(new) selected") : String(localized: "Selection cleared")).post()
        }
        .onChange(of: model.editingTitleID) { _, id in
            updateTypingLock()
            // The row gives up the keyboard so its title field can take it.
            if id != nil { focusedRow = nil }
        }
        .onChange(of: model.newSubtaskParentID) { _, id in
            updateTypingLock()
            if id != nil { focusedRow = nil }
        }
        .onChange(of: model.renamingSubtaskID) { _, id in
            updateTypingLock()
            if id != nil { focusedRow = nil }
        }
    }

    /// What the model and the view's own state change.
    private func observingModel<Content: View>(_ content: Content) -> some View {
        content
        // An agent's `show`: the row it brought into view takes the
        // keyboard (round 5, F3), once the list has it.
        .onChange(of: model.scrollRequest) { _, request in
            takeScrollRequest(in: model.tab)
            guard let request else { return }
            let destination = request.tab ?? model.tab
            DispatchQueue.main.async {
                guard model.tab == destination else { return }
                setFocus(request.id)
            }
        }
        // A page or tab change ends a drag, closes a row's pickers and ends
        // a menu's binding.
        .onChange(of: model.hides) { _, _ in cancelTransientState() }
        // A row's picker goes with its row (H10-03): its card closed with
        // the anchor, and the page leaves edit mode with it.
        .onChange(of: store.revision) { _, _ in closePickerOfAMissingRow() }
        // A menu opening decides whether the last press opened it: if not
        // (the keyboard, VoiceOver, another menu), no earlier binding holds.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
            // A glass menu names the press that opened it (it opens a turn
            // after the press, when the current event may have moved on).
            pointer.menuBegan(with: (note.userInfo?[AtticGlassMenu.openerKey] as? NSEvent) ?? NSApp.currentEvent)
        }
        .onChange(of: model.tab) { _, _ in
            IdleLatencyTrace.point("task_tab_observed")
            cancelTransientState()
            // Each page keeps its own query; the field lets the keyboard go
            // with the page it searched (read when the change lands: a
            // search opened on the new page meanwhile keeps it).
            if searchFocused, searchTab != model.tab { searchFocused = false }
            // The last page's row keeps no claim on the keyboard. Nothing
            // writes a row focus state on a tab change: the leaving host
            // gives the keyboard up (`releaseKeyboard`), its rows' focus
            // state goes nil with it, and the model let go of its copy as
            // the tab changed (host-boundary.md §5.1, KB-CLAIM-RACE).
            // A tab, a key, ⌘1–3, `show` or Search: the page goes straight
            // there. A swipe's own live tab leaves the page with the fingers.
            if !swipe.isTracking {
                IdleLatencyTrace.span("task_tab_showPagerPage") { model.showPagerPage() }
            }
        }
        // What the scroll monitor reads that lives in the view.
        .onChange(of: design.reduceMotion, initial: true) { _, reduced in swipe.reduced = reduced }
        .onChange(of: drag != nil, initial: true) { _, dragging in
            swipe.dragActive = dragging
            // However the drag ended (a page change, a hide), the card goes,
            // and with it a cross-day target and the drop days.
            if !dragging {
                pointer.liftedCard.end()
                endDayDrop()
            }
        }
        .onChange(of: pagerBand, initial: true) { _, band in swipe.band = band }
        // Find, or a view, changes what a list holds: the list starts at
        // its top, at the first match (deep review P2-01: a query typed
        // far down a long list left an empty viewport past the matches).
        .onChange(of: model.trimmedQuery(for: .now)) { _, _ in showListTop(.now) }
        .onChange(of: model.trimmedQuery(for: .backlog)) { _, _ in showListTop(.backlog) }
        // Done's query is published to the Done page alone: its own watcher.
        .background(TasksDoneQueryWatcher(results: model.doneResults, model: model, changed: { showListTop(.done) },
                                          applied: { if drawnSearch.shown != searchShown { searchRedraw &+= 1 } }))
        .onChange(of: model.viewOptions(for: .now)) { _, _ in showListTop(.now) }
        .onChange(of: model.viewOptions(for: .backlog)) { _, _ in showListTop(.backlog) }

        // Search (the menu-bar item): the keyboard goes to the Done page's
        // search field on the tabs' line, not the add bar.
        .onChange(of: model.pendingSearchFocus, initial: true) { _, pending in
            guard pending else { return }
            model.pendingSearchFocus = false
            beginSearch()
        }
        // The shell's toast and notices sit above everything in the bottom
        // stack, so a selection bar or paste offer never hides under them.
        .background(TasksNoticeClearance(stack: bottomStack, bottomInset: bottomInset, contentBottom: layout.contentInsets.bottom))
    }

    /// A list whose rows a query or a view changed: back to its top, where
    /// its first match is (deep review P2-01). Once the list has laid out
    /// what it now holds (the next turn); a list not built starts at its
    /// top when it is.
    private func showListTop(_ tab: TasksTab) {
        model.scrollOffsets[tab] = nil
        DispatchQueue.main.async { [listProxies] in
            guard let scroll = listProxies.scrollViews[tab] else { return }
            TasksScrollKeeper.scrollToTop(scroll)
        }
    }

    /// A `show`'s scroll request, taken once by the list that holds its
    /// row, as soon as that list is built (round 10).
    private func takeScrollRequest(in tab: TasksTab) {
        guard let proxy = listProxies.lists[tab] else { return }
        let ids = tab == .done ? model.doneDays().flatMap { $0.rows.map(\.id) } : model.rows(for: tab).map(\.id)
        guard let request = model.claimScrollRequest(holding: ids, in: tab) else { return }
        let place = rowPlace(request.id, in: tab)
        DispatchQueue.main.async { [listProxies] in
            // The list's own AppKit scroll view first, to the row's place
            // from the rows' heights (a lazy list has not built a far row
            // yet); then SwiftUI's scroll to the row itself, which centres
            // it exactly once it is built.
            if let place, let scroll = listProxies.scrollViews[tab] { TasksScrollKeeper.centre(place, in: scroll) }
            scroll(proxy, to: request.id, in: tab, anchor: .center)
        }
    }

    /// Scrolls a list to `id`'s row: on Done, to the line that draws it
    /// (`TasksDoneSlots`).
    private func scroll(_ proxy: ScrollViewProxy, to id: UUID, in tab: TasksTab, anchor: UnitPoint? = nil) {
        if tab == .done, let line = doneSlots.line(for: id) {
            proxy.scrollTo(line, anchor: anchor)
        } else {
            proxy.scrollTo(id, anchor: anchor)
        }
    }

    /// Whether Done's rows hold nothing of their own, so a new query's rows
    /// may come up in the views that drew the last query's
    /// (`TasksDoneSlots`): no keyboard focus, selection, editor, pop-over,
    /// details, drag or file on them, the pointer over none of them, and
    /// VoiceOver off. Otherwise each task's row is drawn by its own view.
    private func doneRowsAreInterchangeable() -> Bool {
        let done = TasksTab.done.rawValue
        return !NSWorkspace.shared.isVoiceOverEnabled
            && drag == nil && metaPopover == nil && fileDropRow == nil
            && model.selection.isEmpty && model.doneDetailID == nil && model.editingTitleID == nil
            && model.renamingSubtaskID == nil && model.newSubtaskParentID == nil
            && focusedRow?.page != done && model.keyboardFocus?.page != done
            && !pointer.isOverRow(on: .done)
    }

    /// A row's top and height in its list's content, from the heights of
    /// the rows (and headings) before it.
    private func rowPlace(_ id: UUID, in tab: TasksTab) -> (top: CGFloat, height: CGFloat)? {
        var top: CGFloat = 0
        if tab == .done {
            if model.showsViewLine(on: .done) { top += AtticLayout.rowPitch }
            for day in model.doneDays() {
                top += TasksDesignMetrics.groupHeaderHeight
                for row in day.rows {
                    let height = pointer.frame(for: TasksRowID(tab: .done, id: row.id))?.height ?? AtticLayout.rowPitch
                    if row.id == id { return (top, height) }
                    top += height
                }
            }
            return nil
        }
        let sections = model.sections(for: tab)
        if model.showsViewLine(on: tab) { top += AtticLayout.rowPitch }
        // Each date group's header, then its rows (none while folded).
        for group in sections.groups {
            if group.showsHeader { top += TasksDesignMetrics.groupHeaderHeight }
            if group.kind == .today, model.nextEvent(on: tab) != nil, !model.folded(on: tab).contains(group.key) {
                top += TasksNextEventRow.height
            }
            for row in sections.groupRows[group.key] ?? [] {
                if row.id == id { return (top, rowHeight(id, in: tab)) }
                top += rowHeight(row.id, in: tab)
            }
        }
        guard tab == .now, !sections.done.isEmpty else { return nil }
        top += AtticCompletedLineMetrics.top + AtticCompletedLineMetrics.height + AtticSpacing.s4
        for row in sections.done {
            if row.id == id { return (top, rowHeight(id, in: tab)) }
            top += rowHeight(row.id, in: tab)
        }
        return nil
    }

    /// The panel must stay open while someone types or picks in it: the add
    /// bar, Done's search, a title or new subtask, or an open picker (which
    /// may reach past the panel, review 16).
    private func updateTypingLock() {
        // A field with the keyboard and nothing open: a hold that lapses
        // once the pointer has left and the keyboard is idle.
        chrome.typingLock(addBarFocused || searchFocused)
        // Edit mode (round 5, the owner's item 2): a title or subtask
        // editor, the strip's pickers, a row's date or tag picker. The panel
        // stays until it closes, wherever the pointer goes. Context menus
        // hold it through the shell's menu-tracking lock; suggestions show
        // only over a draft, which the composer lock holds.
        chrome.editLock(model.editingTitleID != nil || model.newSubtaskParentID != nil || model.renamingSubtaskID != nil
            || composerPickerOpen || metaPopover != nil || selectionPicker != nil)
    }

    /// When a change elsewhere (an agent's delete or move) takes the row of
    /// an open date, tag or Move to Task list out of its page, the list is
    /// closed: its card already left with the row, and an open one holds
    /// the panel and the page's keys (H10-03).
    private func closePickerOfAMissingRow() {
        guard let open = metaPopover else { return }
        let hasAnchor: Bool
        if open.tab == .done {
            let task = store.listedRecord(withID: open.id)
            let query = model.doneSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            hasAnchor = task?.status == .done && (query.isEmpty || task?.title.localizedStandardContains(query) == true)
        } else {
            hasAnchor = model.rows(for: open.tab).contains { $0.id == open.id }
        }
        let hasTargets = open.targets.allSatisfy { store.listedRecord(withID: $0) != nil }
        let hasChild = open.kind != .move || (model.expanded.contains(open.id)
            && open.targets.allSatisfy { store.record(withID: $0)?.parentID == open.id })
        if !hasAnchor || !hasTargets || !hasChild { metaPopover = nil }
    }

    /// A drag in progress and a row's pickers end when the panel hides or
    /// the page changes (review 1); nothing stays lifted.
    private func cancelTransientState() {
        tabTarget.cancel()
        TasksDragCancellation.cancel(in: pointer.view?.window)
        cancelDrag()
        if metaPopover != nil { metaPopover = nil }
        if selectionPicker != nil { selectionPicker = nil }
        pointer.endInvocation()
    }

    // MARK: - Tabs

    /// Now · Backlog · Done under the header, in place of a title and the
    /// page pill. The tabs stay put while the pages swipe under them. A
    /// magnifier sits at the line's end on every page (owner item 17, card B
    /// of v22; follow-up part 2, item 6), and on Now and Later View Options
    /// after it; while searching, the search field takes the line.
    private var tabs: some View {
        #if DEBUG
        Self.tabsEvaluations += 1
        #endif
        let chrome = layout.chromeInsets
        let control = AtticControlSize.headerControl
        let shown = drawnSearchShown
        let _ = searchRedraw
        return VStack(alignment: .leading, spacing: 0) {
            // The top row (Accepted 2026-10-29/30): Now · Backlog · Done in
            // words, ••• and Search on the right; the search folds the
            // rest away and fills the row. No filter button or list chips:
            // the tag bar at the bottom filters.
            PanelTopRow(page: .tasks, layout: layout, searchOpen: shown,
                        moreCommands: { model.tab == .done ? model.doneCommands() : viewCommands(for: model.tab) }) {
                TasksTopTabs(selection: Binding(get: { model.tab }, set: {
                    switch $0 {
                    case .now: IdleLatencyTrace.controlDispatched(.taskNow)
                    case .backlog: IdleLatencyTrace.controlDispatched(.taskLater)
                    case .done: IdleLatencyTrace.controlDispatched(.taskDone)
                    }
                    model.select(tab: $0)
                }))
            } search: {
                if shown {
                    Group {
                        if model.tab == .done {
                            TasksDoneSearchField(model: model, input: model.doneSearchInput,
                                                 isFocused: $searchFocused, onEscape: endSearch, header: true)
                        } else {
                            AtticTabsSearchField(placeholder: model.searchPlaceholder(for: model.tab),
                                                 text: Binding(get: { model.searchQuery(for: model.tab) },
                                                               set: { model.setSearchQuery($0, for: model.tab) }),
                                                 isFocused: $searchFocused, floating: true, onEscape: endSearch,
                                                 header: true)
                        }
                    }
                    .accessibilityIdentifier(model.tab == .done ? "tasks-done-search" : "tasks-find")
                    .id(model.tab)
                    .transition(PanelTopRowLayout.fieldTransition)
                } else {
                    // Find (⌘F) on every page: Done's search.
                    PanelTopRowSearchButton(label: model.tab == .done ? "Search done tasks (⌘F)" : "Find (⌘F)",
                                            identifier: model.tab == .done ? "tasks-done-search-button" : "tasks-find-button",
                                            action: beginSearch)
                        .transition(.opacity)
                }
            }
            // ⌥⌘V's anchor where ••• sits, mounted whatever the row shows.
            .overlay(alignment: .topTrailing) {
                AtticMenuAnchor(holder: viewOptionsAnchor, isMenuTrigger: false)
                    .frame(width: control, height: control)
                    .padding(.top, chrome.top)
                    .padding(.trailing, chrome.trailing + control + PanelTopRowLayout.gap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The search opens with the design's ease (240 ms) and leaves at once.
        .animation(PanelTopRowLayout.searchAnimation(shown: shown, reduceMotion: design.reduceMotion), value: shown)
        .onChange(of: searchShown) { _, _ in
            PerformanceSignposts.watchFrames("SearchMotion", seconds: 0.35)
        }
    }

    /// Whether `x` is on the open search field's stretch of the top row
    /// (the whole row, inset to the chrome on both sides).
    private func searchLineContains(x: CGFloat) -> Bool {
        let field = PanelTopRowLayout.fieldFrame(layout, panelWidth: pageSize.width)
        return x >= field.minX && x <= field.maxX
    }

    /// Clear filters (the design's empty state): the search ends and the
    /// filters return to All; the sort is kept.
    private func clearFilters(on tab: TasksTab) {
        model.setSearchQuery("", for: tab)
        searchFocused = false
        model.showAll(on: tab)
    }

    /// A date group's (or a Done day's) header was clicked: its body closes
    /// or opens like the design's `overflow: hidden` body (`TasksFold`);
    /// under Reduce Motion it changes at once.
    private func toggleGroup(_ key: String, on tab: TasksTab, animation: Animation?) {
        foldGeneration += 1
        TasksFold.turn(key, on: tab, folded: model.folded(on: tab).contains(key), animation: animation,
                       generation: foldGeneration, state: Binding(get: { [model] in model.foldTurn }, set: { [model] in model.foldTurn = $0 })) { [model] key in model.toggleGroup(key, on: tab) }
    }

    /// A header's folded look: the turn's while its group turns.
    static func shownFolded(_ turn: TasksFoldTurn?, folded: Bool) -> Bool {
        turn?.headerFolded ?? folded
    }

    /// A group row's fold modifier: open and unclipped unless its group turns.
    static func foldBody(_ turn: TasksFoldTurn?, place: TasksFoldPlace?) -> TasksFoldBody {
        guard let turn else { return TasksFoldBody(progress: 1, place: nil) }
        return TasksFoldBody(progress: turn.progress, place: place)
    }

    /// Each drawn row's place in its turning group (heights as measured,
    /// or as estimated before the row was ever drawn).
    private func foldPlaces(_ rows: [TasksListRow], in tab: TasksTab) -> [UUID: TasksFoldPlace] {
        TasksFold.places(rows) { row in
            let measured = pointer.frame(for: TasksRowID(tab: tab, id: row.id))?.height ?? 0
            return measured > 0 ? measured : estimatedHeight(row)
        }
    }

    /// The last icon's glass circle ends on the controls' line, under the
    /// corner button above it (top glass; its glyph within half a point of
    /// where it was).
    private var lineEndInset: CGFloat { AtticTopGlassMetrics.lineEndInset }

    /// The search is on the tabs' line while it has the keyboard or a
    /// query (owner item 17; every page since item 6); Esc, or clearing and
    /// leaving, returns the tabs.
    private var searchShown: Bool {
        searchFocused || !model.searchQuery(for: model.tab).isEmpty
    }

    /// `searchShown`, noted as the page draws it (`drawnSearch`).
    private var drawnSearchShown: Bool {
        let shown = searchShown
        drawnSearch.shown = shown
        return shown
    }

    /// View Options (item 6, option A): Show, the priority filter, Sort
    /// by, Reset View; the system's own menu (type-select, Return,
    /// VoiceOver), each choice ticked.
    func viewCommands(for tab: TasksTab) -> [AtticMenuCommand] {
        let view = model.viewOptions(for: tab)
        func set(_ change: @escaping (inout TasksViewOptions) -> Void) -> () -> Void {
            { [model] in
                var next = model.viewOptions(for: tab)
                change(&next)
                model.setViewOptions(next, for: tab)
            }
        }
        var list: [AtticMenuCommand] = []
        // Status (Accepted 2026-11-13, 3A), on Now only: Backlog holds only
        // backlog tasks. One pick per group; the groups combine.
        if tab == .now {
            list.append(.header(String(localized: "Status")))
            let statuses: [(TasksViewOptions.Status, String)] = [(.any, String(localized: "Any Status")),
                                                                 (.inProgress, String(localized: "In Progress")),
                                                                 (.toDo, String(localized: "To Do"))]
            list += statuses.map { status, title in
                AtticMenuCommand(verbatim: title, state: view.status == status ? .on : .off, action: set { $0.status = status })
            }
        }
        // "Show" became Date (13 Nov).
        list.append(.header(String(localized: "Date")))
        let shows: [(TasksViewOptions.Show, String)] = [(.all, String(localized: "Any Date")),
                                                        (.dueOrOverdue, String(localized: "Due or Overdue")),
                                                        (.overdueOnly, String(localized: "Overdue Only"))]
        list += shows.map { show, title in
            AtticMenuCommand(verbatim: title, state: view.show == show ? .on : .off, action: set { $0.show = show })
        }
        let priorities: [(TasksViewOptions.Priority, String)] = [(.any, String(localized: "Any Priority")),
                                                                 (.mediumAndHigh, String(localized: "Medium and High")),
                                                                 (.highOnly, String(localized: "High Only"))]
        // Status, Date, Priority and Sort By each under a header; choices carry no
        // icon (Dropdown content: answers, owner, 2026-10-24, sheet 5).
        list.append(.header(String(localized: "Priority")))
        list += priorities.map { entry in
            AtticMenuCommand(verbatim: entry.1, state: view.priority == entry.0 ? .on : .off, action: set { $0.priority = entry.0 })
        }
        list.append(.header(String(localized: "Sort By")))
        let sorts: [(TasksViewOptions.Sort, String)] = [(.manual, String(localized: "Manual Order")),
                                                        (.dueDate, String(localized: "Due Date")),
                                                        (.priority, String(localized: "Priority"))]
        list += sorts.map { sort, title in
            AtticMenuCommand(verbatim: title, state: view.sort == sort ? .on : .off, action: set { $0.sort = sort })
        }
        // Reset View puts back everything, the picked tags too (13 Nov).
        list.append(AtticMenuCommand(verbatim: String(localized: "Reset View"),
                                     isDisabled: view.isDefault && model.tagPicks(on: tab).isEmpty, startsSection: true) {
            [model] in model.resetView(on: tab)
        })
        return list
    }

    /// ⌥⌘V, or a click on the button: the menu under the button.
    private func openViewOptions() {
        guard model.tab != .done else { return }
        swipe.cancel()
        if let anchor = viewOptionsAnchor.view, anchor.window != nil, let open = pointer.openViewOptions {
            open(anchor)
            return
        }
        viewOptionsAnchor.open(viewCommands(for: model.tab))
    }

    /// ⌥⌘V on Now or Later while this page is shown in its key window,
    /// with no editor or pop-over open (the add bar or Find may have the
    /// keyboard: the key is never theirs). True when it took the key.
    private func viewOptionsPressed(_ event: NSEvent) -> Bool {
        guard Self.answersViewOptions(event: event, pageShown: model.isPageShown, tab: model.tab,
                                      pageWindow: pointer.view?.window, popoverOpen: AtticTextInput.isPopoverOpen),
              model.editingTitleID == nil, model.newSubtaskParentID == nil, model.renamingSubtaskID == nil,
              metaPopover == nil, drag == nil else { return false }
        openViewOptions()
        return true
    }

    /// Whether ⌥⌘V belongs to View Options (pure, tested directly).
    static func answersViewOptions(event: NSEvent, pageShown: Bool, tab: TasksTab, pageWindow: NSWindow?, popoverOpen: Bool) -> Bool {
        guard pageShown, tab != .done, !popoverOpen, let pageWindow, event.window === pageWindow, pageWindow.isKeyWindow,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .option],
              event.keyCode == 9 || event.charactersIgnoringModifiers?.lowercased() == "v" else { return false }
        return true
    }

    /// The magnifier, ⌘F, typing on the Done page, or the menu bar's
    /// Search: the keyboard goes to the search field on the tabs' line.
    private func beginSearch() {
        // Every way into the search is an explicit choice of page: a swipe
        // in progress ends here (round 10, Astra's round 9 check).
        swipe.cancel()
        addBarFocused = false
        // No row stays lit behind the search (round 5, the owner's item 16).
        focusedRow = nil
        model.clearSelection()
        searchTab = model.tab
        searchFocused = true
    }

    /// ⌘F while this page is the one the shell shows, on any page (Done's
    /// search, Now's and Later's Find), in its own key window, with no
    /// pop-over open: the search takes the tabs' line.
    /// True when it took the key. A Tasks page kept built behind Notes or
    /// Canvas never answers (round 7, R2).
    private func findPressed(_ event: NSEvent) -> Bool {
        guard Self.answersFind(event: event, pageShown: model.isPageShown, tab: model.tab,
                               pageWindow: pointer.view?.window, popoverOpen: AtticTextInput.isPopoverOpen) else { return false }
        beginSearch()
        return true
    }

    /// Esc in a subtask's field (a new one, or a rename): it stops. Here,
    /// as for the Done search: the panel's hosting view answers Esc itself,
    /// so the field's exit command did not always reach it (round 10, CI
    /// run 3: the new-subtask field stayed open and the quick look with it).
    private func editorEscapePressed(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              model.isPageShown, !AtticTextInput.isPopoverOpen, let window = pointer.view?.window, event.window === window,
              !Self.isComposing(window.firstResponder), (window.firstResponder as? NSTextView)?.isFieldEditor == true else { return false }
        if let parent = model.newSubtaskParentID {
            model.cancelEditing()
            setFocus(parent)
            return true
        }
        if model.renamingSubtaskID != nil {
            model.cancelSubtaskRename()
            return true
        }
        return false
    }

    /// Move to Task…'s subtask when its pop-over has just closed (A10).
    nonisolated static func subtaskToRefocus(closed old: TasksMetaPopover?, now new: TasksMetaPopover?) -> UUID? {
        guard new == nil, let old, old.kind == .move else { return nil }
        return old.targets.first
    }

    // MARK: Tab

    /// Tab and ⇧Tab walk the page's own order (A10, `TasksTabOrder`): the
    /// panel's key loop is AppKit's (`AtticPanelHostingView`, the import
    /// freeze), and AppKit's loop took the keyboard to rows out of view, with
    /// no ring and no scroll, and stopped on nothing. Every stop here is
    /// drawn: a row scrolls into view and shows its ring as it is reached.
    /// Asked at the key press only, never during layout. Editors, pickers,
    /// the add bar's suggestions and an input method keep their own Tab.
    private func tabPressed(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 48 else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers.isEmpty || modifiers == .shift,
              let window = pointer.view?.window, event.window === window else { return false }
        return tabPressed(backward: modifiers == .shift)
    }

    /// NSTextView may consume Tab before the page's local key monitor sees it.
    /// Both routes use the same visible-stop order and focus settlement.
    private func tabPressed(backward: Bool) -> Bool {
        guard model.isPageShown, let window = pointer.view?.window, window.isKeyWindow,
              !AtticTextInput.isPopoverOpen, !Self.isComposing(window.firstResponder),
              model.editingTitleID == nil, model.newSubtaskParentID == nil, model.renamingSubtaskID == nil,
              metaPopover == nil, selectionPicker == nil, !composerPickerOpen, drag == nil else { return false }
        // A field of another kind keeps its Tab; the add bar's suggestion
        // list takes it (review 15).
        if AtticTextInput.hasKeyboard, !addBarFocused, !searchFocused { return false }
        if addBarFocused, TasksAddBar.showsSuggestion(model: model, text: model.addBarState) { return false }
        // The panel's card, open over the page, keeps its own Tab.
        if panelComposer?.isOpen() == true { return false }
        let stops = tabStops()
        let current = currentTabStop(in: stops)
        guard let next = TasksTabOrder.next(after: current, in: stops, forward: !backward) else { return false }
        focusTracker.noteKeyboardNavigation()
        moveKeyboard(to: next, from: current, in: stops)
        return true
    }

    /// The page's stops as drawn now (`TasksTabOrder.stops`).
    private func tabStops() -> [TasksTabStop] {
        let tab = model.tab
        let ids = visibleIDs()
        var open: [UUID: [UUID]] = [:]
        if tab != .done, !model.expanded.isEmpty {
            for row in model.rows(for: tab) where model.expanded.contains(row.id) && row.status != .done {
                open[row.id] = row.subtasks.map(\.id)
            }
        }
        let draft = !model.addBarState.text.text.trimmingCharacters(in: .whitespaces).isEmpty
        return TasksTabOrder.stops(find: searchShown, rows: ids.map { ($0, open[$0] ?? []) },
                                   strip: draft && model.pasteOffer == nil && NSApp.isFullKeyboardAccessEnabled,
                                   plus: panelComposer != nil,
                                   tagKey: panelComposer != nil && !model.tagChips().isEmpty && !selectionBarShown,
                                   tagMatch: tagBarState?.isOpen == true && model.tagPicks(on: tab).showsMatch)
    }

    /// Where the keyboard is among `stops`, if it is on one.
    private func currentTabStop(in stops: [TasksTabStop]) -> TasksTabStop? {
        if searchFocused { return .find }
        if addBarFocused { return .addBar }
        if focusRequests.current?.base is PanelPlusFocusID { return .plus }
        if focusRequests.current?.base is PanelTagKeyFocusID {
            if case .match = tagBarState?.cursor, stops.contains(.tagMatch) { return .tagMatch }
            return .tagKey
        }
        if let strip = focusRequests.current?.base as? AtticStripFocusID { return .strip(strip) }
        if let subtask = model.focusedSubtaskID, stops.contains(.subtask(subtask)) { return .subtask(subtask) }
        if let id = focusedID { return .row(id) }
        return nil
    }

    private func moveKeyboard(to stop: TasksTabStop, from current: TasksTabStop?, in stops: [TasksTabStop]) {
        let tab = model.tab
        tabTarget.request(stop)
        switch stop {
        case .find:
            focusedRow = nil
            addBarFocused = false
            searchFocused = true
        case .addBar:
            focusedRow = nil
            searchFocused = false
            addBarFocused = true
        case let .strip(button):
            focusedRow = nil
            searchFocused = false
            addBarFocused = false
            tabTarget.queueControlFocus(button, for: stop, in: tab, model: model, requests: focusRequests)
        case let .row(id):
            searchFocused = false
            addBarFocused = false
            // From a field, or round the end: the list goes to the row's
            // place first (a far row of a lazy list is not built yet).
            if !TasksTabOrder.isListNeighbour(current, of: stop, in: stops),
               let scroll = listProxies.scrollViews[tab], let place = rowPlace(id, in: tab) {
                TasksScrollKeeper.centre(place, in: scroll)
            }
            settleKeyboard(on: stop, in: tab, attempts: Self.tabSettleAttempts, landed: { focusedID == id }, revealing: id) {
                setFocus(id)
            }
        case let .subtask(id):
            focusedRow = nil
            searchFocused = false
            addBarFocused = false
            let parent = TasksTabOrder.parent(of: id, in: stops)
            settleKeyboard(on: stop, in: tab, attempts: Self.tabSettleAttempts, landed: { model.focusedSubtaskID == id },
                           revealing: parent) {
                focusRequests.focus(AtticSubtaskFocusID(id: id))
            }
        case .plus:
            focusedRow = nil
            searchFocused = false
            addBarFocused = false
            tagBarState?.setCursor(nil)
            tabTarget.queueControlFocus(PanelPlusFocusID(), for: stop, in: tab, model: model, requests: focusRequests)
        case .tagKey, .tagMatch:
            // "#" before "+", then the Any · All switch while it shows
            // (Accepted 2026-11-13, keyboard).
            focusedRow = nil
            searchFocused = false
            addBarFocused = false
            if stop == .tagMatch {
                tagBarState?.setCursor(.match(model.tagPicks(on: tab).match))
            } else if case .match = tagBarState?.cursor {
                tagBarState?.setCursor(nil)
            }
            tabTarget.queueControlFocus(PanelTagKeyFocusID(), for: stop, in: tab, model: model, requests: focusRequests)
        }
    }

    /// How many frames Tab's row may take to be built and settle in view.
    static let tabSettleAttempts = 8

    /// Gives `stop` the keyboard (`focus`) and brings row `revealing` into
    /// the list's clear part, a frame at a time until the focus has landed
    /// and the row needs no more scrolling (A10, CI: the list's own reveal
    /// did not run for a focus the page set, and a row a lazy list had not
    /// built could not take the keyboard, which then stayed where it was).
    /// A later Tab, or another page, ends it.
    private func settleKeyboard(on stop: TasksTabStop, in tab: TasksTab, attempts: Int, landed: @escaping () -> Bool,
                                revealing row: UUID?, focus: @escaping () -> Void) {
        let generation = tabTarget.generation
        func attempt(_ left: Int) {
            guard tabTarget.isCurrent(stop, generation: generation), model.tab == tab, model.isPageShown else { return }
            if !landed() { focus() }
            var scrolled = false
            if let row, let proxy = listProxies.lists[tab] { scrolled = revealRow(row, in: tab, proxy: proxy, glides: false) }
            guard left > 1, scrolled || !landed() else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { attempt(left - 1) }
        }
        attempt(attempts)
    }

    /// Esc with no field typing, wherever the keyboard is in the page (a
    /// menu that just closed, a click on the bar or the space under the
    /// rows leaves no row focused, and the list's own key handler never
    /// ran: round 12, CU bug 4, the expanded quick look stayed and the
    /// panel closed). The same chain as the list's.
    private func pageEscapePressed(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              model.isPageShown, let window = pointer.view?.window, event.window === window, window.isKeyWindow,
              // The panel's open Composer is the topmost Escape target.
              panelComposer?.isOpen() != true,
              !AtticTextInput.hasKeyboard, !AtticTextInput.isPopoverOpen, !Self.isComposing(window.firstResponder),
              model.editingTitleID == nil, model.newSubtaskParentID == nil, model.renamingSubtaskID == nil,
              !addBarFocused, !searchFocused, metaPopover == nil,
              // An open tag bar takes Esc first (it closes).
              !PanelTagBarState.ownsEscape else { return false }
        let visible = visibleIDs()
        return handleEscape(visible: visible, current: keyboardRow(visible: visible))
    }

    /// Esc's chain (spec § Keyboard map): a drag in progress stops, a Done
    /// detail closes, a search ends, then the open quick look closes (the
    /// keyboard's row, or the only one open) and the keyboard returns to its
    /// row (review UX 2), then a multi-selection clears. False when nothing
    /// was left for Esc to do, so it goes on to the panel.
    private func handleEscape(visible: [UUID], current: UUID?) -> Bool {
        if drag != nil { cancelDrag(returning: true); return true }
        if model.tab == .done, model.doneDetailID != nil { model.doneDetailID = nil; return true }
        // A search left with its query: Esc ends it (the tabs return).
        if !model.searchQuery(for: model.tab).isEmpty { endSearch(); return true }
        let open = current.flatMap { model.expanded.contains($0) ? $0 : nil }
            ?? (model.expanded.count == 1 ? model.expanded.first.flatMap { visible.contains($0) ? $0 : nil } : nil)
            ?? model.selection.first { model.expanded.contains($0) && visible.contains($0) }
        if let open {
            toggleExpanded(open)
            setFocus(open)
            return true
        }
        if model.selection.count > 1 { model.clearSelection(); return true }
        return false
    }

    /// ⌘Z and ⇧⌘Z with no field typing: the Tasks history, wherever the
    /// keyboard is in the page (round 10, CI run 3: after a click on the
    /// selection bar no view in the page had the keyboard, so the list's
    /// own ⌘Z never ran). A field that is typing keeps its own.
    private func undoPressed(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, model.isPageShown, let window = pointer.view?.window, event.window === window,
              window.isKeyWindow, !AtticTextInput.hasKeyboard, event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
        switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case .command: model.undo()
        case [.command, .shift]: model.redo()
        default: return false
        }
        return true
    }

    /// ⌘C, ⌘D and ⇧⌘I on the row the keyboard is on (or the selection):
    /// before any menu sees them (round 10), as ⌘F is, since the app's Edit
    /// menu answers ⌘C itself. ⌘C and ⌘D run the command the row's menu
    /// holds for their key (`taskCommands`), so the key and the menu can
    /// never differ; ⇧⌘I opens the task's page. An editor or a picker keeps every
    /// key; the composer and Find keep the keys they act on
    /// (`typingFieldPasses`).
    private func taskShortcutPressed(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, model.isPageShown, let window = pointer.view?.window, event.window === window,
              window.isKeyWindow, model.editingTitleID == nil, model.newSubtaskParentID == nil,
              model.renamingSubtaskID == nil, metaPopover == nil, drag == nil else { return false }
        if AtticTextInput.hasKeyboard || addBarFocused || searchFocused {
            return typingFieldShortcutPressed(event, in: window)
        }
        let shortcuts = [AtticTaskShortcut.page, AtticTaskShortcut.copy, AtticTaskShortcut.duplicate] + AtticTaskShortcut.priorities
        guard let shortcut = shortcuts.first(where: {
            AtticTaskShortcut.matches($0, characters: event.charactersIgnoringModifiers, keyCode: event.keyCode, modifiers: event.modifierFlags)
        }) else { return false }
        let visible = visibleIDs()
        guard let current = model.shortcutRow(focusedRow: keyboardRow(visible: visible), visible: Set(visible)) else { return false }
        // No right-click's binding decides a key's targets.
        pointer.endInvocation()
        if shortcut == AtticTaskShortcut.page {
            // ⇧⌘I opens the task's page (Accepted 2026-10-30).
            actions(for: current, in: model.tab).openPage()
            return true
        }
        // A dimmed command still owns its key: nothing runs, nothing else
        // gets it (one-item plan, "Menus and keyboard").
        guard let command = AtticMenuCommand.keyOwner(for: shortcut, in: taskCommands(current, tab: model.tab)) else { return false }
        if !command.isDisabled { command.action() }
        return true
    }

    /// The rule for a typing field (the composer, Find) with the keyboard
    /// while rows are selected, as the menu model has it: a key equivalent
    /// goes to the field when the field acts on it, else to the command
    /// that acts on the selection (CU recheck 4b, P2: with the composer
    /// focused, ⇧⌘I and ⌘Return did nothing for a selected Later row).
    /// - The field keeps text editing, ⌘C and ⌘D (the Edit menu's, on its
    ///   text) and ⌥⌘0–3, as before.
    /// - ⇧⌘I, which no typing field acts on, opens the selected row's
    ///   page (Accepted 2026-10-30).
    /// - ⌘Return stays the composer's while it holds a draft (it adds the
    ///   task and opens it); with no draft to add, and in Find, which has
    ///   no ⌘Return, it opens the selected row's files.
    /// Editors (a title, a subtask) and pickers keep every key.
    static func typingFieldPasses(_ shortcut: KeyboardShortcut, composerDraft: String?) -> Bool {
        if shortcut == AtticTaskShortcut.page { return true }
        if shortcut == AtticTaskShortcut.openPage {
            return composerDraft?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
        }
        return false
    }

    /// `typingFieldPasses` for the composer or Find with the keyboard: the
    /// key runs as the selected row's command, never as the field's key.
    private func typingFieldShortcutPressed(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard addBarFocused || searchFocused, !AtticTextInput.isPopoverOpen, !Self.isComposing(window.firstResponder),
              let shortcut = [AtticTaskShortcut.page, AtticTaskShortcut.openPage].first(where: {
                  AtticTaskShortcut.matches($0, characters: event.charactersIgnoringModifiers, keyCode: event.keyCode,
                                            modifiers: event.modifierFlags)
              }),
              Self.typingFieldPasses(shortcut, composerDraft: addBarFocused ? model.addBar.text : nil),
              !model.selection.isEmpty else { return false }
        let visible = visibleIDs()
        guard let current = model.shortcutRow(focusedRow: nil, visible: Set(visible)) else { return false }
        pointer.endInvocation()
        if shortcut == AtticTaskShortcut.page {
            AtticTextInput.passingToSelection { actions(for: current, in: model.tab).openPage() }
            return true
        }
        guard let command = AtticMenuCommand.command(for: shortcut, in: taskCommands(current, tab: model.tab)) else { return false }
        AtticTextInput.passingToSelection { command.action() }
        return true
    }

    /// Esc with the keyboard in the Done search ends it. Here, not in the
    /// field's exit command: the panel's hosting view answers Esc itself
    /// (it ends a resize or move, else passes it up), so SwiftUI's exit
    /// command never reached the field inside the panel (round 7, found by
    /// the shell test).
    private func searchEscapePressed(_ event: NSEvent) -> Bool {
        guard searchFocused, model.isPageShown, event.keyCode == 53,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              !AtticTextInput.isPopoverOpen, let window = pointer.view?.window, event.window === window,
              // An input method composing keeps its Esc: it cancels the
              // composition, and only the next Esc ends the search (G2).
              !Self.isComposing(window.firstResponder) else { return false }
        endSearch()
        return true
    }

    /// Whether a mouse event lands on the page's search field itself.
    static func isOnSearchField(_ event: NSEvent, in window: NSWindow, placeholder: String) -> Bool {
        guard let content = window.contentView,
              let field = AtticTabsSearchField.searchField(in: content, placeholder: placeholder) else { return false }
        return field.bounds.contains(field.convert(event.locationInWindow, from: nil))
    }

    /// The responder is a text view with marked text (an input method
    /// composing).
    static func isComposing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.hasMarkedText() == true
    }

    /// Where the pager takes a swipe or a wheel: over the lists, between
    /// the tabs' band and the bottom stack's (the header, the tabs and the
    /// add bar keep theirs; over the header a swipe toward the panel's
    /// edge still hides the panel), on the page the shell shows, with no
    /// ⌘, ⌥ or ⌃ held.
    static func pagerTakes(_ event: NSEvent, pointer: TasksPointer, band: TasksPagerBand, stackHeight: CGFloat,
                           pageShown: Bool) -> Bool {
        guard pageShown, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              let point = pointer.location(of: event), let view = pointer.view else { return false }
        return band.contains(point, height: view.bounds.height, stackHeight: stackHeight)
    }

    /// The pager's band in the page (see `pagerTakes`).
    private var pagerBand: TasksPagerBand {
        TasksPagerBand(top: viewportTop, bottomInset: bottomInset)
    }

    /// Whether ⌘F belongs to the page's search (pure, tested directly).
    static func answersFind(event: NSEvent, pageShown: Bool, tab: TasksTab, pageWindow: NSWindow?, popoverOpen: Bool) -> Bool {
        guard pageShown, !popoverOpen, let pageWindow, event.window === pageWindow, pageWindow.isKeyWindow,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "f" else { return false }
        // A note's writing with the keyboard (a task's note over Notes) owns
        // ⌘F for its own Find.
        if pageWindow.firstResponder is NoteEditorTextView { return false }
        return true
    }

    /// "2 in Later" in Find's count (T3): that tab, the query kept, the
    /// keyboard back in the search field.
    private func followSearch(from tab: TasksTab, to target: TasksTab) {
        model.followSearch(from: tab, to: target)
        searchTab = target
        searchFocused = true
    }

    /// Esc (or the field's "Esc"): the search ends, the tabs return, and the
    /// Done log shows whole again.
    private func endSearch() {
        model.setSearchQuery("", for: model.tab)
        searchFocused = false
    }

    /// ↓ in the search field: the keyboard goes to the first match, so
    /// Return (the title) and the row's keys work from there; Esc there
    /// ends the search. Nothing to reach: the field keeps the key.
    private func searchDownPressed(_ event: NSEvent) -> Bool {
        guard searchFocused, model.isPageShown, event.keyCode == 125,
              event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
              !AtticTextInput.isPopoverOpen, let window = pointer.view?.window, event.window === window,
              !Self.isComposing(window.firstResponder) else { return false }
        if model.tab == .done { model.flushDoneSearchInput() }
        guard !model.searchQuery(for: model.tab).isEmpty,
              let first = visibleIDs().first else { return false }
        searchFocused = false
        focusTracker.noteKeyboardNavigation()
        model.selectOnly(first)
        DispatchQueue.main.async { setFocus(first) }
        return true
    }

    /// Where the lists' first row rests: under the tabs, as before.
    private var listTop: CGFloat { TasksViewport.listTop(tabsTop: tabsTop) }


    /// The viewport ends below the tallest control on the tabs line (the
    /// Find field and the quiet buttons are taller than the tab labels).
    private var viewportTop: CGFloat { TasksViewport.controlsBottom(tabsTop: tabsTop) }

    /// The tabs' band owns its clicks (review 9): a row scrolled under it
    /// is not clickable through it. The header above owns its own (the
    /// window drag region).
    private var tabsBand: some View {
        Color.clear
            .frame(height: viewportTop)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityHidden(true)
    }

    /// What the lists keep clear at the bottom: the whole bottom stack as
    /// measured (the add bar, the strip, a selection bar or paste offer),
    /// its margin, and the 16 pt the list keeps from the bar.
    private var bottomClearance: CGFloat {
        TasksViewport.bottomClearance(stackHeight: bottomControlsHeight, bottomInset: bottomInset)
    }

    private var bottomInset: CGFloat { max(AtticSpacing.panelMargin, layout.chromeInsets.bottom) }
    /// The page's size now, for event handlers: its own view's bounds (the
    /// layout carries no size). Before the page has a view, nothing is
    /// under the pointer.
    private var pageSize: CGSize { pointer.view?.bounds.size ?? .zero }

    private var bottomMargin: CGFloat { TasksViewport.bottomMargin(bottomInset: bottomInset) }

    /// Brings a row into the part of the list nothing covers (keys, a new
    /// task): the page's geometry decides how.
    @discardableResult
    /// `glides`: the list glides there on the settle spring, moved by its
    /// clip view (`TasksScrollGlide`), never by an animated `scrollTo` (the
    /// list hang, 2026-10-28); a row not laid out yet is jumped to.
    private func revealRow(_ id: UUID, in tab: TasksTab, proxy: ScrollViewProxy, glides: Bool) -> Bool {
        let frame = pointer.frame(for: TasksRowID(tab: tab, id: id))
        let viewport = pageSize.height
        let reveal = TasksViewport.reveal(frame: frame, height: rowHeight(id, in: tab),
                                          viewport: viewport,
                                          listTop: listTop,
                                          bottomMargin: bottomMargin,
                                          bottomClearance: bottomClearance)
        if glides, let frame, let scroll = listProxies.scrollViews[tab],
           let delta = TasksViewport.revealDelta(reveal, frame: frame, viewport: viewport, listTop: listTop,
                                                 bottomClearance: bottomClearance) {
            let settle = AtticMotionPreset.settle.spring(in: .current)
            listProxies.glide(for: tab).run(by: delta, in: scroll, spring: Spring(duration: settle.response, bounce: settle.bounce))
            return true
        }
        switch reveal {
        case .none: return false
        case .minimal: scroll(proxy, to: id, in: tab)
        case let .bottom(fraction): scroll(proxy, to: id, in: tab, anchor: UnitPoint(x: 0, y: fraction))
        }
        return true
    }

    // MARK: - Pages

    /// The three pages side by side, placed by the pager's position (round
    /// 9: the page owns the swipe, see `TasksPager.swift`). Only the page
    /// shown is built, and the pages beside it only while a swipe or a
    /// slide shows them (`TasksPagerSpan`); only the page shown takes
    /// clicks and is read by VoiceOver.
    ///
    /// The pager's size is a layout input: nothing here reads it as a value.
    /// A reader around the pages handed them each new size, and every step
    /// of a resize then re-made the pages, with a new root for the shown
    /// tab's host and an update of each hidden one (resize-cause.md, cause
    /// 2). The slots fill what they are offered and slide by their own
    /// width (`TasksPagerSlide`); the swipe hears the width as it changes.
    private var pager: some View {
        ZStack(alignment: .topLeading) {
            TasksPagerPages(span: swipe.span, model: model, store: store, motion: swipe.motion, count: TasksTab.allCases.count,
                            page: { index, drawn in page(TasksTab.allCases[index], drawn: drawn) })
            if TasksPagerMotion.tracing {
                TasksPagerTrace(motion: swipe.motion)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { swipe.width = $0 }
    }

    /// A page; `drawn` false: kept built but hidden (its list's scroll
    /// view is hidden in AppKit: it draws nothing and VoiceOver skips it).
    private func page(_ tab: TasksTab, drawn: Bool) -> some View {
        // The tab's content redraws when it is built again; its focus owner
        // alone redraws for focusable rows coming and going, and the
        // content again only when its focused row changes.
        let generation = TasksRowFocusLink.nextGeneration()
        // A row's focus changes inside its tab's host; the page hears it
        // through the owner (the outward notification, host-boundary.md §5,
        // HB-02). The handler is the owner's, never stored in the link: the
        // link is the page's state, so a handler of the page kept there
        // would keep the page, its model and its pointer for good (HB-10).
        return TasksRowFocusOwner(tab: tab, link: rowFocus, changed: { holds in listFocusChanged(tab, holds: holds) }) { holds in
            TasksPageFocusedContent(generation: generation, listFocused: holds) {
                pageContent(tab, drawn: drawn)
            }
            .equatable()
        }
        #if DEBUG
        // Counts each new environment written below the tab's key handler
        // (`TasksPageRenderProbe.environmentsBelowTabKeys`), as the page's.
        .transformEnvironment(\.self) { _ in TasksPageRenderProbe.environmentsBelowTabKeys += 1 }
        #endif
        // The page's keys reach a tab whose list has the keyboard here, in
        // the tab's host (a key does not cross to the page's handler in the
        // panel's host). The tab's box, not the page: one captured
        // reference keeps the closure the same value on every pass (PR 68).
        .onKeyPress(phases: .down) { [box = tabKeyHandlers[tab]] press in box.press(press) }
    }

    private func pageContent(_ tab: TasksTab, drawn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            switch tab {
            case .now, .backlog:
                listPage(tab, drawn: drawn)
            case .done:
                TasksDonePage(model: model, updates: drawn ? model.cellUpdates : TasksCellUpdates.quiet,
                              results: drawn ? model.doneResults : TasksDoneResults.quiet, store: store,
                              listTop: listTop, bottomClearance: bottomClearance,
                              bottomMargin: bottomMargin, viewportTop: viewportTop, bottomInset: bottomInset, bottomStack: bottomStack, drawn: drawn,
                              reveal: $doneReveal,
                              revealRow: { id, proxy in revealRow(id, in: .done, proxy: proxy, glides: false) },
                              cell: { row, run in cell(row, tab: .done, run: run, drawn: drawn) },
                              proxies: listProxies,
                              pointer: pointer,
                              focusSelection: { id in setFocus(id) },
                              registerList: { proxy in
                                  listProxies.lists[.done] = proxy
                                  takeScrollRequest(in: .done)
                              },
                              slots: doneSlots,
                              rowsAreInterchangeable: { doneRowsAreInterchangeable() },
                              foldTurn: model.foldTurn,
                              toggleDay: { key in
                                  toggleGroup(key, on: .done, animation: design.reduceMotion ? AtticMotionScale.reducedChange : TasksDesignMetrics.curve(0.26))
                              },
                              foldPlaces: { rows in foldPlaces(rows, in: .done) })
            }
        }
        // Larger corners move the pin (and the add bar) inward; the tabs
        // and the list follow, so the tabs stay on the pin's edge.
        .padding(.horizontal, cornerInset)
    }

    /// The page's edge: the circles (16 in the page) sit on Tasks' content
    /// line, 8 inside the controls' line at this corner size (spacing B),
    /// so the row pills' edges are on the controls' line.
    private var cornerInset: CGFloat {
        AtticLayout.tasksPageEdge(chromeInset: layout.chromeInsets.leading)
    }


    private func listPage(_ tab: TasksTab, drawn: Bool) -> some View {
        #if DEBUG
        TasksPageRenderProbe.readHeld(model, list: true)
        #endif
        let (rows, sections, _, ids, _, _) = model.listSnapshot(for: tab)
        let travel = design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.settle.animation(reduceMotion: false)
        let view = model.viewOptions(for: tab)
        let query = model.trimmedQuery(for: tab)
        // A group's fold turn (fix round 2), read here as a value: the
        // list's content is redrawn only when what it captures changes.
        let turn = model.foldTurn.flatMap { $0.tab == tab ? $0 : nil }
        let turningPlaces = turn.map { foldPlaces(sections.groupRows[$0.key] ?? [], in: tab) } ?? [:]
        // The list's top, read here as a value for the same reason: it
        // grows while the tag chip row is open (owner, 2026-10-28: read
        // inside the closure, it stayed shut and the chips covered rows).
        let listTop = self.listTop, viewportTop = self.viewportTop
        // Everything the list's body draws from, as values (Option A): its
        // ids and headers, and what is the same for every row. A change
        // that moves no row and no header (a tick, an edit, a selection
        // move) leaves it equal, the body is not run, and the one row it
        // changed redraws from its own state.
        let showsViewLine = model.showsViewLine(on: tab)
        let showsEmpty = sections.open.isEmpty && sections.groups.isEmpty
        let listKey = TasksListBodyKey(
            tab: tab, drawn: drawn, entries: model.listSkeleton(for: tab), statesDropped: model.rowStatesDropped(on: tab),
            doneIDs: tab == .now && model.completedTodayExpanded ? sections.done.map(\.id) : [],
            doneCount: tab == .now ? sections.done.count : 0,
            completedTodayExpanded: model.completedTodayExpanded,
            showsViewLine: showsViewLine, view: view, picks: model.tagPicks(on: tab),
            filterHidden: showsViewLine ? model.filterHiddenCount(for: tab) : nil,
            turn: turn, turningPlaces: turningPlaces, folded: model.folded(on: tab), nextEvent: model.nextEvent(on: tab),
            reorderFade: reorderFade, hasQuery: !query.isEmpty, emptyQuery: showsEmpty ? query : "",
            openIsEmpty: sections.open.isEmpty, groupsIsEmpty: sections.groups.isEmpty,
            searchCount: !query.isEmpty && !sections.open.isEmpty
                ? model.listSearchCount(for: tab).map { TasksListBodyKey.SearchCount(matches: $0.matches, total: $0.total) } : nil,
            elsewhere: !query.isEmpty && (!sections.open.isEmpty || showsEmpty) ? model.searchMatchesElsewhere(from: tab) : [],
            offersLater: tab == .now && showsEmpty ? model.offersLater : false,
            cells: cellContext(tab: tab, drawn: drawn),
            live: model.editingTitleID != nil || metaPopover?.tab == tab ? TasksListLiveRow() : nil)
        return ScrollViewReader { proxy in
            ScrollView(.vertical) {
                TasksListBody(key: listKey) { key in listRows(key) }
                .equatable()
                .backgroundPreferenceValue(AtticSelectedRunBounds.self) { anchors in
                    AtticJoinedSelectedRuns(anchors: anchors)
                }
                .animation(reorderFade.isEmpty ? AtticMotionScale.gapClose(travel, afterRowsLeave: rowsLeaving) : nil, value: ids)
                // The list's place is kept while its page is not built.
                .background(TasksScrollKeeper(model: model, tab: tab, proxies: listProxies, pointer: pointer,
                    focusSelection: { id in setFocus(id) }, drawn: drawn).accessibilityHidden(true))
                // Rows hold their hover while the list scrolls (the tint hold).
                .environment(\.atticRowHoverGate, listProxies.hoverGate(for: tab))
                // The clearance past the add bar's zone is room at the end
                // of the list, not margin (see `TasksViewport.bottomMargin`);
                // the open "+" card adds its own (P4).
                .modifier(TasksComposerRoomPadding(base: bottomClearance - bottomMargin, stack: bottomControlsHeight))
            }
            .modifier(PanelTransitScrollIndicators())
            .tasksListEdges(top: viewportTop, listTop: listTop, bottomInset: bottomInset,
                            bottomMargin: bottomMargin, bottomClearance: bottomClearance, stack: bottomStack)
            .onChange(of: model.expanded) { previous, current in
                // A quick look can grow below the floating bottom bar. The
                // action still exists in accessibility there, but a mouse
                // click hits the bar instead of "Add subtask". Reveal the
                // expanded height in the unobstructed list viewport.
                guard tab == model.tab, let id = current.subtracting(previous).first,
                      let row = rows.first(where: { $0.id == id }) else { return }
                DispatchQueue.main.async {
                    guard model.expanded.contains(id),
                          let frame = pointer.frame(for: TasksRowID(tab: tab, id: id)) else { return }
                    let expanded = CGRect(origin: frame.origin,
                                          size: CGSize(width: frame.width, height: max(frame.height, estimatedHeight(row))))
                    let reveal = TasksViewport.reveal(frame: expanded, height: expanded.height,
                                                      viewport: pageSize.height,
                                                      listTop: listTop, bottomMargin: bottomMargin,
                                                      bottomClearance: bottomClearance)
                    guard let delta = TasksViewport.revealDelta(reveal, frame: expanded,
                                                                 viewport: pageSize.height,
                                                                 listTop: listTop, bottomClearance: bottomClearance),
                          delta > 0 else { return }
                    if let scroll = listProxies.scrollViews[tab] {
                        listProxies.glide(for: tab).run(by: delta, in: scroll,
                            spring: Spring(duration: AtticMotionPreset.settle.spring(in: .current).response,
                                           bounce: AtticMotionPreset.settle.spring(in: .current).bounce))
                    } else {
                        scroll(proxy, to: id, in: tab, anchor: .top)
                    }
                }
            }
            // An agent's `show`, or a task just added: the row comes into view.
            // The list registers where it can be scrolled; the page takes
            // a `show`'s request to it (below), also one made before this
            // list was built (round 10, Astra's round 9 check).
            .onAppear {
                listProxies.lists[tab] = proxy
                takeScrollRequest(in: tab)
            }
            .onChange(of: model.addedRequest) { _, request in
                guard let request, tab == model.tab else { return }
                // The row exists once the store's change reaches the list.
                DispatchQueue.main.async {
                    revealRow(request.id, in: tab, proxy: proxy, glides: travel != nil)
                }
            }
            // A row the keyboard completed leaves its place: the keyboard
            // moves on to the row that took it (review 8). A row the pointer
            // completed takes nothing with it: no row is lit that the person
            // did not reach (round 5).
            .onChange(of: ids) { old, new in
                if tab == model.tab { PerformanceSignposts.watchFrames("RowsMotion", seconds: 0.35) }
                // The cursor, or the one a prune cleared as its row left
                // (`departingCursor`): the prune runs before this change.
                let departing = model.departingCursor.flatMap { $0.page == tab.rawValue ? $0.id : nil }
                if tab == model.tab { model.departingCursor = nil }
                guard tab == model.tab, let focused = focusedID ?? departing, !new.contains(focused),
                      let index = old.firstIndex(of: focused), !new.isEmpty else { return }
                guard focusTracker.isKeyboardDriving else {
                    focusedRow = nil
                    return
                }
                let next = new[min(index, new.count - 1)]
                setFocus(next)
                model.selectOnly(next)
            }
        }
    }

    /// The page-wide values a row's cell is built from (`TasksCellKey`'s
    /// part that is the same for every row).
    private func cellContext(tab: TasksTab, drawn: Bool) -> TasksListCellContext {
        TasksListCellContext(isActive: model.tab == tab && model.isPageShown, opensTaskNotes: opensTaskNotes,
                             cornerSize: layout.cornerSize, contentInsets: layout.contentInsets,
                             chromeInsets: layout.chromeInsets, reduceMotion: design.reduceMotion,
                             hapticsEnabled: design.hapticsEnabled, palette: tagColouring.palette,
                             references: [ObjectIdentifier(model), ObjectIdentifier(store), ObjectIdentifier(dragSession),
                                          ObjectIdentifier(pointer)])
    }

    /// The list's body (Option A): run only when its key changes, and it
    /// draws from the key alone, never from a value the page read on a pass
    /// that did not change the key. Its rows look their rows up by id.
    private func listRows(_ key: TasksListBodyKey) -> some View {
        let tab = key.tab, drawn = key.drawn
        let reduceMotion = key.cells.reduceMotion
        let travel = reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.settle.animation(reduceMotion: false)
        #if DEBUG
        TasksPageRenderProbe.listBodyRuns += 1
        #endif
        return LazyVStack(alignment: .leading, spacing: 0) {
            // An active filter never hides silently (item 6): what
            // is shown, and Show All.
            if key.showsViewLine {
                // Every filter, the tags too, and how many are
                // hidden; Show All clears them and keeps the order
                // (Accepted 2026-11-13).
                let parts = TasksPanelDesign.viewLine(view: key.view, picks: key.picks, hidden: key.filterHidden)
                AtticViewLine(summary: parts.map(\.plain).joined(), parts: parts,
                              actionTitle: String(localized: "Show All")) {
                    model.showAll(on: tab)
                }
                .accessibilityIdentifier("tasks-view-line")
            }
            // The date groups (the owner's panel design): a header
            // folds or unfolds its rows.
            ForEach(key.entries) { entry in
                let turning = key.turn?.matches(tab, entry.groupKey) ?? false
                let folded = Self.shownFolded(turning ? key.turn : nil, folded: key.folded.contains(entry.groupKey))
                if let id = entry.rowID {
                    listCell(id, tab: tab, drawn: drawn)
                        .id(id)
                        .opacity(key.reorderFade.contains(id) ? 0.001 : 1)
                        // A moved row pops back in with the feel (1, none, in Calm).
                        .scaleEffect(key.reorderFade.contains(id) ? AtticMotionPreset.settle.hiddenScale(reduceMotion: reduceMotion) : 1)
                        // A turning group's body closes or opens over
                        // its rows (fix round 2).
                        .modifier(Self.foldBody(turning ? key.turn : nil, place: key.turningPlaces[id]))
                        // A row added drops into its place (round 9);
                        // a row leaving fades and shrinks on the exit.
                        .transition(AtticMotionScale.rowTransition(reduceMotion: reduceMotion))
                } else {
                    let header = entry.header ?? TasksListSkeletonEntry.Header(kind: .noDate, title: "", isOverdue: false, count: 0)
                    // One view per entry (scale-work audit #1): the
                    // header and the next event share one root, so the
                    // lazy list can count its entries without running
                    // each one's builder; with 0, 1 or 2 views here a
                    // page pass ran the row builder of every entry
                    // above the shown rows.
                    VStack(alignment: .leading, spacing: 0) {
                        if header.showsHeader {
                            // A row dragged into this day marks its header
                            // (Adaptive picks), read in the header's own body.
                            TasksDayDropHeader(drop: pointer.dayDrop, key: entry.groupKey) { targeted in
                                TasksGroupHeader(title: header.title, count: header.count, folded: folded,
                                                 overdue: header.isOverdue, isDropTarget: targeted) {
                                    toggleGroup(entry.groupKey, on: tab, animation: reduceMotion ? AtticMotionScale.reducedChange : TasksDesignMetrics.curve(0.26))
                                }
                            }
                            .modifier(TasksLineHover(pointer: pointer, key: "group:" + entry.groupKey, tab: tab))
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.slotSpace(tab)) } action: { [pointer, tab, key = entry.groupKey] frame in
                                if tab == .now { pointer.setHeaderFrame(frame, for: key) }
                            }
                            .onDisappear { [pointer, tab, key = entry.groupKey] in
                                if tab == .now { pointer.setHeaderFrame(nil, for: key) }
                            }
                            .id("group:" + entry.groupKey)
                            .accessibilityIdentifier("tasks-group-\(entry.groupKey)")
                        }
                        // The next event at the top of Today (read-only; a
                        // click opens that day on the Calendar page).
                        if header.kind == .today, !folded, let event = key.nextEvent {
                            TasksNextEventRow(event: event, open: { model.openNextEvent() })
                                .modifier(TasksLineHover(pointer: pointer, key: "next-event", tab: tab))
                                .id("next-event")
                        }
                    }
                    // A new day's heading comes in once the one it
                    // replaces in that place has moved on (Accepted
                    // 2026-11-04: one state at a time).
                    .transition(PanelTakeTurns.transition(reduceMotion: reduceMotion,
                                                          after: AtticMotionPreset.settle.duration * 0.6))
                }
            }
            if key.hasQuery, !key.openIsEmpty, let count = key.searchCount {
                // Find's quiet count, and the other tabs' matches (T3).
                TasksFindCountLine(text: String(localized: "\(count.matches) of \(count.total) tasks on \(tab.title)"),
                                   countID: "tasks-find-count",
                                   elsewhere: key.elsewhere,
                                   follow: { followSearch(from: tab, to: $0) })
                    .frame(height: AtticLayout.rowPitch)
                    .padding(.leading, TasksDesignMetrics.textX)
            } else if key.openIsEmpty, key.groupsIsEmpty {
                // The owner's panel design's empty states.
                let empty = TasksPanelDesign.empty(tab: tab, query: key.emptyQuery, view: key.view, picks: key.picks)
                TasksEmptyState(empty: empty, clear: { clearFilters(on: tab) },
                                action: tab == .now && key.offersLater && !empty.canClear
                                    ? (String(localized: "Choose from Backlog"), { model.select(tab: .backlog) }) : nil,
                                // T3: no results here, the other tabs' matches as links.
                                elsewhere: key.hasQuery ? key.elsewhere : [],
                                follow: { followSearch(from: tab, to: $0) })
            }
            // Done tasks recede into one quiet line; a click shows
            // them under it (and hides them again).
            if tab == .now, key.doneCount > 0 {
                AtticCompletedLine(title: String(localized: "Completed today"), count: key.doneCount,
                                   isExpanded: key.completedTodayExpanded) {
                    withAnimation(travel) {
                        model.toggleCompletedToday()
                    }
                }
                .accessibilityIdentifier("tasks-completed-today")
                .modifier(TasksLineHover(pointer: pointer, key: "completed-today", tab: tab))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: Self.slotSpace(tab)) } action: { [pointer, tab] frame in
                    pointer.setCompletedTodayFrame(frame, for: tab)
                }
                .onDisappear { [pointer, tab] in pointer.setCompletedTodayFrame(nil, for: tab) }
                // Under an empty message it is the next row (one
                // row apart); after tasks, 12 below the last one.
                .padding(.top, key.openIsEmpty
                    ? (AtticLayout.rowPitch - AtticCompletedLineMetrics.height) / 2
                    : AtticCompletedLineMetrics.top)
                .padding(.bottom, key.completedTodayExpanded ? AtticSpacing.s4 : 0)
                if key.completedTodayExpanded {
                    ForEach(key.doneIDs, id: \.self) { id in
                        listCell(id, tab: tab, drawn: drawn)
                            .id(id)
                            .transition(.asymmetric(
                                insertion: .identity,
                                removal: AtticMotionScale.deleteExit(reduceMotion: reduceMotion)))
                    }
                }
            }
        }
    }

    /// A listed row's cell, its row looked up by id as the list holds it
    /// now (one view, whether or not it is found).
    @ViewBuilder
    private func listCell(_ id: UUID, tab: TasksTab, drawn: Bool) -> some View {
        if let listed = model.listRow(id, on: tab) {
            cell(listed.row, tab: tab, run: listed.run, drawn: drawn)
        } else {
            Color.clear.frame(height: 0)
        }
    }

    // MARK: - Row

    /// `drawn` false: the page is kept built but not drawn; the row does no
    /// work until it is (round 11).
    @ViewBuilder
    private func cell(_ row: TasksListRow, tab: TasksTab, run: AtticSelectionRun, drawn: Bool = true) -> some View {
        let id = row.id
        let editing = model.editingTitleID == id
        // The row's own state (slice 1b): the cell observes it, and nothing
        // else of the model, so a change runs only the cells it changed.
        let state = model.rowState(for: row, tab: tab, run: run)
        let _ = state.setDrawn(drawn)
        #if DEBUG
        let _ = TasksCellBodyCounts.notePass(TasksRowID(tab: tab, id: id), palette: tagColouring.palette)
        #endif
        // The wrapper is skipped by a page pass that changes nothing in its
        // key (slice 1a), and then keeps the closures of the pass that last
        // built it. So they read only what that page copy still reads as it
        // is now (its model, its state, its pointer and drag session), or
        // what is in the key; nothing they use is worked out when the
        // wrapper is built. The drag group is read when a drag starts.
        TasksReorderCell(
            // The row's own fields (its row, run, selection, quick look,
            // editor) are not in the key: the wrapper reads them from its
            // state (Option A), so a pass that rebuilt the key for another
            // reason does not run it again for a change it already drew.
            key: TasksCellKey(id: id, tab: tab, drawn: drawn, context: cellContext(tab: tab, drawn: drawn),
                              isLive: editing || metaPopover?.id == id || (tab == .done && model.doneDetailID == id),
                              state: ObjectIdentifier(state), mark: state.drawMark),
            model: model, state: state,
            id: id, tab: tab, group: { dragGroup(of: id, in: tab) },
            drag: $drag, metaPopover: $metaPopover, fileDropRow: $fileDropRow, dragOutRow: $dragOutRow,
            session: dragSession,
            pointer: pointer,
            allowsStart: { point in allowsDragStart(at: point, of: id, in: tab) },
            heights: { rowHeight($0, in: tab) },
            onBegin: { beginRowDrag(id, in: tab) },
            onMove: { [pointer, dragSession] translation in
                pointer.liftedCard.follow(translation, horizontal: dragSession.horizontalTranslation)
            },
            onEnd: finishDrag,
            onPushPastGroup: { pushedPastGroup(in: tab) },
            crossDay: { location in updateDayDrop(for: id, in: tab, at: location) }
        ) { live in
            cellRow(tab: tab, live: live)
        } below: { live in
            cellBelow(tab: tab, live: live)
        }
        .equatable()
        // Files dropped on a row: one drop destination for the page
        // (`fileDropTarget(at:)`), not one per row (round 11: a drop
        // destination on every row made a screenful of rows slower to build).
    }

    /// A row's content in its wrapper: run in the wrapper's own body, from
    /// the row's state as the wrapper read it (slice 1b: a wrapper run by
    /// its state keeps the closures of the page pass that last built it, so
    /// nothing here is read from that pass).
    @ViewBuilder
    private func cellRow(tab: TasksTab, live: TasksCellLive) -> some View {
        let row = live.state.row
        let id = row.id
        let run = live.state.run
        let isSelected = live.state.isSelected
        let isExpanded = live.state.isExpanded
        // Only the page that answers the keyboard opens an editor: the
        // copy a kept page draws of the same task shows none (round 12).
        let editing = live.state.isEditingTitle && live.isActive
        #if DEBUG
        let _ = TasksCellBodyCounts.noteBuilder(TasksRowID(tab: tab, id: id), palette: tagColouring.palette)
        let _ = pointer.noteDrawnFocus(TasksRowID(tab: tab, id: id), live.focus.isFocused)
        #endif
        // The row redraws only when what it shows changed (round 11):
        // every change to the page's model reached every row's cell, and
        // each rebuilt its whole row. An editor or a picker open on the
        // row always redraws it (they show live state).
        TasksRowSnapshot(key: TasksRowKey(model: row.model, status: row.status, isSelected: isSelected, selectionRun: run, isExpanded: isExpanded,
                                          isDropTarget: live.isDropTarget, isFocused: live.focus.isFocused, tab: tab,
                                          layout: layout, isLive: editing || live.metaPopover != nil)) {
            #if DEBUG
            let _ = TasksCellBodyCounts.noteLeaf(TasksRowID(tab: tab, id: id), model: row.model,
                                                 isSelected: isSelected, isFocused: live.focus.isFocused)
            #endif
            let rowActions = actions(for: id, in: tab, status: row.status)
            #if DEBUG
            let _ = TasksCellBodyCounts.noteLeafActions(TasksRowID(tab: tab, id: id),
                                                        rowActions.accessibilityActions(for: row.model.state).map(\.name))
            #endif
            let drawRow = {
                AtticTaskRow(
                    model: row.model,
                    isSelected: isSelected,
                    selectionRun: run,
                    isExpanded: isExpanded,
                    dropLabel: live.isDropTarget ? (model.services.addFilesToTaskNote != nil ? String(localized: "Add to task's note")
                                                                                                : String(localized: "Add to page")) : nil,
                    actions: rowActions,
                    onToggleExpanded: { toggleExpanded(id) },
                    onSelect: { rowClicked(id, tab: tab) },
                    // Done's rows too (the design's goOn and double-click).
                    onOpenPage: opensTaskNotes ? { openTaskNote(id) } : nil,
                    focus: live.focus,
                    titleEditing: editing ? titleEditing(for: id) : nil,
                    // Every row, done ones too (round 10): a finished task shows
                    // no date or tags, but its pickers open from its row.
                    meta: rowMeta(for: id, open: live.metaPopover),
                    onActions: { anchor in showActions(for: id, anchor: anchor, tab: tab) },
                    attachmentTiles: row.model.tileFiles.isEmpty ? nil : AnyView(TasksFileTiles(files: row.model.tileFiles))
                )
                // A kept page that is not shown opens no menu.
                .atticContextMenu { model.isPageShown && model.tab == tab ? taskCommands(row.id, tab: tab) : [] }
            }
            if editing {
                TasksTitleDraftView(draft: model.titleDraft, content: drawRow)
            } else {
                drawRow()
            }
        }
        .equatable()
    }

    /// What opens under a row (Done's details, failures, the quick look):
    /// run in the wrapper's own body.
    @ViewBuilder
    private func cellBelow(tab: TasksTab, live: TasksCellLive) -> some View {
        let row = live.state.row
        let id = row.id
        let active = live.isActive
        let failure = live.state.failure
        let subtasks = live.state.subtaskEditing
        // A Done log task's details open under its row (Esc or the
        // menu closes them), raised over the list like a pop-over.
        // Only on Done (round 12's identity: Now's "Completed today"
        // draws the same task, and never opens these).
        if live.state.isDoneDetailOpen, let detail = model.doneDetail(for: id) {
            TasksDoneDetailView(detail: detail, store: store, restore: {
                // The details close only once the restore saved; a
                // failure shows under the row with Retry (round 4).
                reportAcknowledged(on: id, retry: { [weak model] in model?.restoreToNow(id) ?? .failed(.taskGone) },
                                   start: { done in model.restoreToNowAcknowledged([id], settled: done) },
                                   onSaved: { model.doneDetailID = nil })
            })
            .padding(.leading, TasksDesignMetrics.textX - AtticPopoverMetrics.padding - AtticPopoverMetrics.rowPadding)
            .padding(.bottom, AtticSpacing.s8)
            // Raised from its row: it unfolds down from it (O14-02) by
            // opacity, scale and travel. A Done row holds no view for its
            // details until they open (the Done Find keystroke budget), so
            // this is a transition: it does not grow from a row's height
            // or sharpen its contents as the dropdowns do.
            .transition(design.reduceMotion ? .opacity.animation(AtticDropdownReveal.fadeAnimation)
                        : AtticDropdownReveal.transformsOnly(fromTop: true))
            .onExitCommand { model.doneDetailID = nil }
        }
        if failure.titleNotSaved {
            AtticErrorLine(message: String(localized: "Not saved"), onRetry: { _ = model.commitTitle() })
                .padding(.leading, TasksDesignMetrics.textX)
        }
        if let failure = failure.row {
            AtticErrorLine(message: failure.canRetry ? String(localized: "Not saved") : failure.message,
                           actionTitle: failure.canRetry ? String(localized: "Retry") : String(localized: "OK"),
                           onRetry: { failure.canRetry ? model.retryRowFailure() : model.dismissRowFailure() })
                .padding(.leading, TasksDesignMetrics.textX)
                .accessibilityIdentifier("tasks-row-failure")
        }
        if live.state.isExpanded {
            TasksSubtaskDraftView(draft: active && (subtasks.isNewSubtaskParent || subtasks.isRenameParent)
                                  ? model.subtaskDraft : .quiet) {
                AtticQuickLook(
                    subtasks: row.subtasks,
                    onToggle: { subtask in model.report(model.toggleSubtask(subtask.id), on: id) { [weak model] in model?.toggleSubtask(subtask.id) ?? .failed(.taskGone) } },
                    onAddSubtask: { model.beginAddingSubtask(to: id) },
                    commands: { subtask in subtaskCommands(subtask, of: id, in: row.subtasks) },
                    onFocusChange: { subtaskID, focused in
                        if focused {
                            model.focusedSubtaskID = subtaskID
                            // One holder: a line that takes the keyboard takes it from its
                            // row, as it took the row's focus. When the list target held it,
                            // its letting go clears the cursor too; when a press claimed the
                            // list in the same turn, the target never read true and nothing
                            // else would.
                            if model.keyboardFocus != nil { cursorMoved(nil, byMouse: true) }
                        } else if model.focusedSubtaskID == subtaskID {
                            model.focusedSubtaskID = nil
                        }
                    },
                    renaming: (active ? subtasks.renamingID : nil).map { renaming in
                        (renaming, AtticTitleEditing(text: $model.subtaskRename, commit: { model.commitSubtaskRename() },
                                                     cancel: { model.cancelSubtaskRename() },
                                                     submit: { model.submitSubtaskRename() },
                                                     accessibilityLabel: String(localized: "Rename subtask"),
                                                     emptyBackspace: { model.backspaceEmptySubtask() },
                                            pageUndo: { native in (model.taskChangeOwnsUndo || !native) && model.undo().isApplied },
                                            pageRedo: { native in (model.taskChangeOwnsRedo || !native) && model.redo().isApplied },
                                            didEdit: { model.noteTextEdit() }))
                    },
                    newSubtask: subtasks.isNewSubtaskParent && active
                        ? AtticTitleEditing(text: $model.newSubtaskTitle, commit: { model.commitNewSubtask() },
                                            cancel: { model.cancelEditing() },
                                            accessibilityLabel: String(localized: "New subtask of \(row.model.title)"),
                                            placeholder: String(localized: "Add subtask…"),
                                            emptyBackspace: { model.backspaceEmptySubtask() },
                                            pageUndo: { native in (model.taskChangeOwnsUndo || !native) && model.undo().isApplied },
                                            pageRedo: { native in (model.taskChangeOwnsRedo || !native) && model.redo().isApplied },
                                            didEdit: { model.noteTextEdit() })
                        : nil,
                    popover: movePopover(parentID: id, open: live.metaPopover),
                    onReorder: { subtaskID, index, group in
                        let move = { [weak model] in
                            guard let model else { return CommandOutcome.failed(.taskGone) }
                            return model.reorderSubtask(subtaskID, toGroupIndex: index, group: group)
                        }
                        if model.report(move(), on: id, retry: move).isApplied {
                            AtticHaptics.tick(enabled: design.hapticsEnabled)
                            AtticSounds.play(.dropped)
                        }
                    }
                )
            }
            // It opens from under its row (a fade in Calm), uncovered
            // as the rows below make room (V-10).
            .transition(AtticMotionPreset.expand.transition(reduceMotion: design.reduceMotion, edge: nil, anchor: .top)
                .combined(with: .atticTopReveal))
            if subtasks.renameFailed {
                AtticErrorLine(message: String(localized: "Not saved"), onRetry: { _ = model.commitSubtaskRename() })
                    .padding(.leading, TasksDesignMetrics.textX)
            }
            if failure.newSubtaskNotSaved {
                AtticErrorLine(message: String(localized: "Not saved"), onRetry: { _ = model.commitNewSubtask() })
                    .padding(.leading, TasksDesignMetrics.textX)
            }
        }
    }

    /// The rows a drag of `id` moves among, read when the drag starts: its
    /// date group, Completed today's rows, or the row alone where the list
    /// has no order to drag to (a sorted view, Done).
    func dragGroup(of id: UUID, in tab: TasksTab) -> [UUID] {
        #if DEBUG
        TasksCellBodyCounts.noteGroupLookup()
        #endif
        guard Self.reorders(tab: tab, manual: model.reorders(on: tab)) else { return [id] }
        let list = model.listSnapshot(for: tab)
        if let entry = list.entries.first(where: { $0.row?.id == id }) { return entry.reorderIDs }
        if let row = list.sections.done.first(where: { $0.id == id }) { return list.idsByStatus[row.status] ?? [] }
        return [id]
    }

    /// Not the circle column (before the row reports its controls), and
    /// never one of the row's controls.
    private func allowsDragStart(at point: CGPoint, of id: UUID, in tab: TasksTab) -> Bool {
        point.x > cornerInset + TasksDesignMetrics.textX - AtticSpacing.s4
            && !dragSession.isOnControl(TasksRowID(tab: tab, id: id), at: point,
                                        rowOrigin: pointer.frame(for: TasksRowID(tab: tab, id: id))?.origin)
    }

    private func beginRowDrag(_ id: UUID, in tab: TasksTab) {
        beginDragSession(in: tab)
        if let origin = pointer.frame(for: TasksRowID(tab: tab, id: id)) {
            pointer.liftedCard.begin(id: id, tab: tab, origin: origin)
            // A haptic on pick-up as well as on the drop (Accepted 2026-11-10).
            AtticHaptics.pickUp(enabled: design.hapticsEnabled)
            pointer.dayDrop.setLineX((origin.minX + TasksDesignMetrics.textX)...(origin.maxX - TasksDesignMetrics.rowPaddingX))
        }
        beginDayDrop(in: tab)
    }

    private func pushedPastGroup(in tab: TasksTab) {
        if Self.reorders(tab: tab, manual: model.reorders(on: tab)) { showBoundaryHint() }
    }

    /// The quick look opens and closes with the expansion motion (review
    /// 21, the Motion Lab: `expand`); Reduce Motion shows it at once.
    private func toggleExpanded(_ id: UUID) {
        PerformanceSignposts.watchFrames("QuickLookMotion", seconds: 0.35)
        withAnimation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.expand.animation(reduceMotion: false)) {
            model.toggleExpanded(id)
        }
    }

    /// The title editor with the add bar's shorthand (owner fix 4).
    private func titleEditing(for id: UUID) -> AtticTitleEditing {
        AtticTitleEditing(
            text: $model.editingTitle,
            commit: {
                let saved = model.commitTitleAcknowledged()
                if saved { setFocus(id) }
                return saved
            },
            cancel: { model.cancelEditing(); setFocus(id) },
            tokens: AtticTitleEditing.Tokens(
                chips: model.titleEdit.tokenChips(parser: model.parser, caret: model.titleEditCaret),
                dismissChip: { range in
                    model.titleHistory.checkpoint(model.titleEdit, selection: model.titleEditCurrentSelection)
                    model.titleEdit.dismiss(range)
                },
                edited: { range, replacement in
                    model.noteTextEdit()
                    model.titleHistory.willEdit(model.titleEdit, selection: model.titleEditCurrentSelection, range: range, replacement: replacement)
                    model.titleEdit.edited(range, replacement: replacement)
                },
                caretMoved: { caret in
                    if model.titleEditCaret != caret { model.titleEditCaret = caret }
                    var shown = model.titleEdit
                    if shown.markShown(parser: model.parser, caret: caret) { model.titleEdit = shown }
                },
                undoDraft: { model.taskChangeOwnsUndo ? nil : model.undoTitleEdit() },
                redoDraft: { model.taskChangeOwnsRedo ? nil : model.redoTitleEdit() },
                selectionMoved: { model.titleEditSelection = $0 },
                undoFallback: { model.undo() },
                redoFallback: { model.redo() }
            )
        )
    }

    // MARK: - A row's date and tags (owner fix 5 C and D)

    /// `open` is the cell's live reading of the open picker: the page's own
    /// state read from a closure the list kept is not current.
    private func rowMeta(for id: UUID, open: TasksMetaPopover?) -> AtticRowMeta {
        AtticRowMeta(
            onDate: { openMeta(.date, on: id) },
            onTags: { openMeta(.tags, on: id) },
            datePresented: metaBinding(.date, id: id, open: open),
            tagsPresented: metaBinding(.tags, id: id, open: open),
            isDateOpen: open?.kind == .date,
            isTagsOpen: open?.kind == .tags,
            datePicker: { AnyView(datePicker(for: id, open: open)) },
            tagPicker: { AnyView(tagPicker(for: id, open: open)) }
        )
    }

    /// A click on a row's date or tags opens its picker for that row alone;
    /// the menu's "Pick a Date…" and "New Tag…" open it for the menu's
    /// targets (a multi-selection too).
    private func openMeta(_ kind: TasksMetaPopover.Kind, on id: UUID, targets: [UUID]? = nil, newTag: Bool = false) {
        metaPopover = TasksMetaPopover(id: id, tab: model.tab, kind: kind, targets: targets ?? [id], newTag: newTag)
    }

    private func metaBinding(_ kind: TasksMetaPopover.Kind, id: UUID, open: TasksMetaPopover?) -> Binding<Bool> {
        let shown = open?.id == id && open?.kind == kind
        return Binding(
            get: { shown },
            set: { now in if !now, shown { metaPopover = nil } }
        )
    }

    private func datePicker(for id: UUID, open: TasksMetaPopover?) -> some View {
        let targets = open?.targets ?? [id]
        // The pop-over closes only once the change saved; a failure stays
        // in it with Retry (round 4).
        return VStack(alignment: .leading, spacing: 0) {
            TaskDatePickerView(
                choices: model.dateChoices,
                selected: model.commonDueDay(targets),
                onPick: { day in
                    model.setDueDayAcknowledged(day, for: targets) { outcome in
                        if model.pickerResult(outcome, on: id, retry: { model.setDueDay(day, for: targets) }) { metaPopover = nil }
                    }
                },
                onRemove: {
                    model.setDueDayAcknowledged(nil, for: targets) { outcome in
                        if model.pickerResult(outcome, on: id, retry: { model.setDueDay(nil, for: targets) }) { metaPopover = nil }
                    }
                }
            )
            TasksPickerFailureLine(model: model, id: id) { metaPopover = nil }
        }
        .onDisappear { model.clearPickerFailure() }
    }

    private func tagPicker(for id: UUID, open: TasksMetaPopover?) -> some View {
        let targets = open?.targets ?? [id]
        return VStack(alignment: .leading, spacing: 0) {
            TaskTagPickerView(
                allTags: model.tagChoices(for: targets),
                state: { model.tagState($0, for: targets) },
                onToggle: { tag in
                    model.toggleTagAcknowledged(tag, for: targets) { outcome in
                        _ = model.pickerResult(outcome, on: id, retry: { model.toggleTag(tag, for: targets) })
                    }
                },
                onCreate: { tag, completed in
                    model.toggleTagAcknowledged(tag, for: targets) { outcome in
                        if model.pickerResult(outcome, on: id, onSaved: completed,
                                              retry: { model.toggleTag(tag, for: targets) }) { completed() }
                    }
                    // Keep the entered tag until the deferred save completes.
                    return false
                },
                focusField: true
            )
            TasksPickerFailureLine(model: model, id: id, closeOnRetrySuccess: nil)
        }
        .onDisappear { model.clearPickerFailure() }
    }

    private func visibleIDs() -> [UUID] {
        model.tab == .done ? model.doneDays().flatMap { $0.rows.map(\.id) } : model.rows(for: model.tab).map(\.id)
    }

    private func rowClicked(_ id: UUID, tab: TasksTab) {
        IdleLatencyTrace.controlDispatched(.rowSelect)
        let modifiers = NSApp.currentEvent?.modifierFlags ?? []
        if AtticTaskRow.currentClickCount >= 2 {
            model.selectOnly(id)
            model.beginEditingTitle(id)
            return
        }
        model.click(id, modifiers: modifiers, visible: visibleIDs())
        setFocus(id)
        IdleLatencyTrace.point("task_row_selected")
    }

    /// What a row offers, decided once for the keys, the circle, VoiceOver
    /// and the right-click menu (Astra 19). A Done page row completes or
    /// un-completes, restores to Now and shows its details (a Done log
    /// task) or its files (one still in Now's done group); nothing else.
    /// One haptic tick per completing command, once it saved (review 22).
    private func completionFeedback(_ outcome: CommandOutcome, _ ids: [UUID]) {
        guard outcome.isApplied, ids.contains(where: { store.listedRecord(withID: $0)?.status == .done }) else { return }
        AtticHaptics.tick(enabled: design.hapticsEnabled)
    }

    /// A row may paint a value copy while its existing atomic command is
    /// queued. Report failures and run focus/haptic effects only on settlement.
    private func reportAcknowledged(on id: UUID, retry: @escaping () -> CommandOutcome,
                                    start: (@escaping (CommandOutcome) -> Void) -> Void,
                                    onSaved: (() -> Void)? = nil) {
        start { [weak model] outcome in
            guard let model else { return }
            if model.report(outcome, on: id, retry: retry).isApplied { onSaved?() }
        }
    }

    /// The one scope rule (review 5): a pointer on a row's own control acts
    /// on that row; the keyboard and menus act on the selection the row is
    /// part of.
    private func commandTargets(for id: UUID) -> [UUID] {
        NSApp.currentEvent?.type == .keyDown ? model.targets(for: id) : [id]
    }

    /// Internal for tests: the keys' and VoiceOver's commands, reported the menu's way. `status`
    /// is the drawn row's own (`TasksListRow.status`, which its key carries), so the commands
    /// offered only on an unfinished row follow the row's saved status; without it the store's
    /// record is read, as a caller that builds the commands when they run (the keys) wants.
    func actions(for id: UUID, in tab: TasksTab, status: TaskStatus? = nil) -> AtticTaskActions {
        if tab == .done {
            return AtticTaskActions(
                // The same scope rule as live rows: the circle acts on its
                // row, Space and the menu on the selection it is part of.
                toggleDone: {
                    IdleLatencyTrace.controlDispatched(.rowTick)
                    let targets = commandTargets(for: id)
                    reportAcknowledged(on: id, retry: { [weak model] in model?.toggleDone(targets) ?? .failed(.taskGone) },
                                       start: { done in model.toggleDoneAcknowledged(targets, settled: done) })
                },
                // ⇧⌘I and a double-click open the task's page, as on Now and
                // Later (the design's goOn); its details stay in the menu.
                openPage: { opensTaskNotes ? openTaskNote(id) : toggleDetails(id) },
                // Round 10: Delete (to Recently Deleted), Edit Title and the
                // metadata edits, without changing completion.
                delete: { deleteAndMoveFocus(model.targets(for: id)) },
                editTitle: {
                    model.selectOnly(id)
                    model.beginEditingTitle(id)
                },
                restoreToNow: {
                    let targets = model.targets(for: id)
                    reportAcknowledged(on: id, retry: { [weak model] in model?.restoreToNow(targets) ?? .failed(.taskGone) },
                                       start: { done in model.restoreToNowAcknowledged(targets, settled: done) })
                },
                copy: { model.copy(model.targets(for: id)) },
                duplicate: { runCommand(on: id) { [weak model] targets in model?.duplicate(targets) ?? .failed(.taskGone) } },
                changePriority: { showPriority(for: id) },
                showActions: { showActions(for: id, anchor: nil, tab: tab) },
                names: .init(openPage: opensTaskNotes ? String(localized: "Open page") : detailsActionName(for: id))
            )
        }
        let unfinished = (status ?? store.record(withID: id)?.status).map { $0 != .done } == true
        return AtticTaskActions(
            // The circle's click acts on its row; Space on a row that is part
            // of a multi-selection acts on the selection, as the menu does
            // (review 5). A failure shows under the row (review 6).
            toggleDone: {
                IdleLatencyTrace.controlDispatched(.rowTick)
                let targets = commandTargets(for: id)
                if targets.count == 1, store.record(withID: id)?.status != .done,
                   !model.completionAcknowledgementPending(for: id) {
                    model.completeAcknowledged(id) { [weak model] outcome in
                        guard let model else { return }
                        let reported = model.report(outcome, on: id) { [weak model] in
                            model?.toggleDone(id) ?? .failed(.taskGone)
                        }
                        completionFeedback(reported, targets)
                    }
                } else {
                    reportAcknowledged(on: id, retry: { [weak model] in model?.toggleDone(targets) ?? .failed(.taskGone) },
                                       start: { done in model.toggleDoneAcknowledged(targets, settled: done) },
                                       onSaved: { completionFeedback(.applied, targets) })
                }
            },
            // ⇧Space (and VoiceOver): start or stop working, with the same
            // failure line and Retry the menu's command shows (round 5, F5).
            toggleWorking: {
                let targets = model.targets(for: id)
                reportAcknowledged(on: id, retry: { [weak model] in model?.toggleWorking(targets) ?? .failed(.taskGone) },
                                   start: { done in model.toggleWorkingAcknowledged(targets, settled: done) })
            },
            openPage: { opensTaskNotes ? openTaskNote(id) : model.openPage(id) },
            // ⌘B: to Later, or back to Now from Later, reported the same way.
            moveToBacklog: {
                let targets = model.targets(for: id)
                let onLater = model.tab == .backlog
                let move = { [weak model] in
                    guard let model else { return CommandOutcome.failed(.taskGone) }
                    return onLater ? model.moveToNow(targets) : model.moveToBacklog(targets)
                }
                reportAcknowledged(on: id, retry: move, start: { done in
                    if onLater { model.moveToNowAcknowledged(targets, settled: done) }
                    else { model.moveToBacklogAcknowledged(targets, settled: done) }
                })
            },
            delete: { deleteAndMoveFocus(model.targets(for: id)) },
            // Return: the title in place.
            editTitle: {
                model.selectOnly(id)
                model.beginEditingTitle(id)
            },
            moveUp: unfinished && model.reorders(on: tab) ? { moveRow(id, by: -1) } : nil,
            moveDown: unfinished && model.reorders(on: tab) ? { moveRow(id, by: 1) } : nil,
            addSubtask: unfinished ? { model.beginAddingSubtask(to: id) } : nil,
            copy: { model.copy(model.targets(for: id)) },
            duplicate: { runCommand(on: id) { [weak model] targets in model?.duplicate(targets) ?? .failed(.taskGone) } },
            changePriority: { showPriority(for: id) },
            showActions: { showActions(for: id, anchor: nil, tab: tab) },
            names: .init(openPage: String(localized: "Open page"))
        )
    }

    /// Phase 3: the host shows task pages (the shell does; the preview and
    /// tests without the service keep the files command on ⌘Return).
    private var opensTaskNotes: Bool { model.services.openTaskNote != nil }

    /// Open Task Note: the task's page over the list (UX plan § 5.3). A
    /// menu's choice runs after AppKit has finished tracking, and a typing
    /// field's key never opens it.
    private func openTaskNote(_ id: UUID) {
        guard !AtticTextInput.ownsCurrentKey else { return }
        guard store.listedRecord(withID: id) != nil, let open = model.services.openTaskNote else { return }
        pointer.endInvocation()
        // Back returns to the selection it left (one of several selected
        // keeps them all).
        if !model.selection.contains(id) { model.selectOnly(id) }
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { open(id) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// A key's or VoiceOver's command on the row's targets, with its
    /// failure under the row (Retry).
    private func runCommand(on id: UUID, _ command: @escaping ([UUID]) -> CommandOutcome) {
        let targets = model.targets(for: id)
        model.report(command(targets), on: id) { command(targets) }
    }

    /// ⌘Return on a Done page row: its details open or close in place, for
    /// a Done log task and one still in Now's done group alike (follow-up
    /// part 2, L6: the date, priority and tags a finished task keeps show
    /// there, with its files).
    private func toggleDetails(_ id: UUID) {
        model.doneDetailID = model.doneDetailID == id ? nil : id
    }

    /// VoiceOver's name for `toggleDetails`.
    private func detailsActionName(for id: UUID) -> String {
        model.doneDetailID == id ? String(localized: "Close details") : String(localized: "Show details")
    }

    /// The right-click menu's name for `toggleDetails`.
    private func detailsMenuTitle(for id: UUID) -> String {
        model.doneDetailID == id ? String(localized: "Close Details") : String(localized: "Show Details")
    }

    private func deleteAndMoveFocus(_ ids: [UUID]) {
        let visible = visibleIDs()
        let next = TaskDeletionFocus.next(visible: visible, deleting: ids)
        // The rows leave first, then the gap closes (Accepted 2026-11-10).
        rowsLeaving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + AtticMotionScale.gapCloseDelay + AtticMotionScale.spatial * 2) {
            rowsLeaving = false
        }
        // Focus moves only once the delete saved (Astra 6); a failure shows
        // under the row the command came from.
        guard let first = ids.first else { return }
        reportAcknowledged(on: first, retry: { [weak model] in model?.delete(ids) ?? .failed(.taskGone) },
                           start: { done in model.deleteAcknowledged(ids, settled: done) },
                           onSaved: {
                               setFocus(next)
                               if let next { model.selectOnly(next) }
                           })
    }

    // MARK: - Right-click menu

    /// The right-click menu: the task's commands (`taskCommands`), the
    /// same list the actions button opens.
    /// Every command a row offers, in one list (round 10: one definition
    /// for the right-click menu, the actions button, and the keys
    /// ⌘C and ⌘D, which run the command this list holds for their key).
    /// It acts on the menu's targets: the row, or the selection it is part
    /// of. Each command shows its key from `AtticTaskShortcut`.
    func taskCommands(_ rowID: UUID, tab: TasksTab) -> [AtticMenuCommand] {
        // The row's identity on its page: a task Now keeps under "Completed
        // today" and its copy on Done are two rows (round 12).
        let key = TasksRowID(tab: tab, id: rowID)
        let id = menuRowID(key)
        let targets = menuTargets(key)
        let single = targets.count == 1
        let listed = targets.compactMap { store.listedRecord(withID: $0) }
        let allDone = !listed.isEmpty && listed.allSatisfy { $0.status == .done }
        let allWorking = !listed.isEmpty && listed.allSatisfy { $0.status == .inProgress }
        let unfinished = store.record(withID: id).map { $0.status != .done } == true
        var list: [AtticMenuCommand] = []
        // A menu for several tasks says so (bug 1): "3 Tasks".
        if !single { list.append(.header(String(localized: "\(targets.count) Tasks"))) }
        if tab == .done {
            // On a selection it restores them all, as one step (round 6).
            list.append(AtticMenuCommand(verbatim: single ? String(localized: "Restore to Now")
                                                          : String(localized: "Restore \(targets.count) Tasks to Now"),
                                         systemImage: "arrow.uturn.backward.circle", startsSection: single) {
                menuCommand(key) { [weak model] targets in model?.restoreToNow(targets) ?? .failed(.taskGone) }
            })
            list.append(AtticMenuCommand(verbatim: String(localized: "Mark as Not Done"), shortcut: AtticTaskShortcut.complete) {
                menuCommand(key) { [weak model] targets in model?.toggleDone(targets) ?? .failed(.taskGone) }
            })
            if single {
                list.append(AtticMenuCommand(verbatim: detailsMenuTitle(for: id), shortcut: opensTaskNotes ? nil : AtticTaskShortcut.openPage) {
                    guard !AtticTextInput.ownsCurrentKey else { return }
                    toggleDetails(menuRowID(key))
                })
            }
        } else {
            list.append(AtticMenuCommand(verbatim: allDone ? String(localized: "Mark as Not Done") : String(localized: "Complete"),
                                         shortcut: AtticTaskShortcut.complete, startsSection: single) {
                if single, store.record(withID: id)?.status != .done,
                   !model.completionAcknowledgementPending(for: id) {
                    guard !AtticTextInput.ownsCurrentKey else { return }
                    pointer.endInvocation()
                    model.completeAcknowledged(id) { [weak model, hapticsEnabled = design.hapticsEnabled] outcome in
                        guard let model else { return }
                        let reported = model.report(outcome, on: id) { [weak model] in
                            model?.toggleDone(id) ?? .failed(.taskGone)
                        }
                        if reported.isApplied { AtticHaptics.tick(enabled: hapticsEnabled) }
                    }
                    return
                }
                menuCommand(key) { [weak model, hapticsEnabled = design.hapticsEnabled] targets in
                    guard let model else { return .failed(.taskGone) }
                    let outcome = model.toggleDone(targets)
                    if outcome.isApplied, targets.contains(where: { model.store.listedRecord(withID: $0)?.status == .done }) {
                        AtticHaptics.tick(enabled: hapticsEnabled)
                    }
                    return outcome
                }
            })
            list.append(AtticMenuCommand(verbatim: allWorking ? String(localized: "Stop Working") : String(localized: "Start Working"),
                                         shortcut: AtticTaskShortcut.working) {
                menuCommand(key) { [weak model] targets in model?.toggleWorking(targets) ?? .failed(.taskGone) }
            })
        }
        // The task menu's content (Dropdown content: answers, owner,
        // 2026-10-24, answer 1 A): Complete, Start Working │ Open Page, Edit
        // Title, Add Subtask │ Date ›, Tags ›, Priority › │ Move to Backlog,
        // More › │ Remove from Tasks, Delete. Copy and Duplicate live in
        // More ›, with Add Files… and Move Up/Down; a selection, which has
        // no More ›, keeps them on the root.
        // Four groups for one task (Menu look picks B, Accepted 2026-11-13):
        // Move to Backlog (or Now) joins Date, Tags and Priority, and More
        // joins Remove from Tasks and Delete. A selection keeps its groups.
        let fourGroups = single
        var opensGroup = true
        if single, opensTaskNotes {
            // Open Page (One item: owner answers, 2026-10-23, answer 3):
            // ⌘Return, a title click and VoiceOver open the same page.
            list.append(AtticMenuCommand(verbatim: String(localized: "Open Page"), shortcut: AtticTaskShortcut.openPage,
                                         startsSection: opensGroup) {
                openTaskNote(menuRowID(key))
            })
            opensGroup = false
        }
        if single {
            list.append(AtticMenuCommand(verbatim: String(localized: "Edit Title"), shortcut: AtticTaskShortcut.editTitle,
                                         startsSection: opensGroup) {
                guard !AtticTextInput.ownsCurrentKey else { return }
                let id = menuRowID(key)
                model.selectOnly(id)
                model.beginEditingTitle(id)
            })
            opensGroup = false
        }
        if single, tab != .done, unfinished {
            list.append(AtticMenuCommand(verbatim: String(localized: "Add Subtask"), startsSection: opensGroup) {
                model.beginAddingSubtask(to: menuRowID(key))
            })
        }
        // Date, Tags and Priority (owner fixes 3 and 5 D): on the menu's
        // targets, a multi-selection too; one step each. Done's rows too,
        // without changing completion (round 10).
        list.append(.submenu(String(localized: "Date"), startsSection: true, width: AtticMenuMetrics.dateMenuWidth,
                             dateCommands(key, targets: targets)))
        list.append(.submenu(String(localized: "Tags"), width: AtticMenuMetrics.wideWidth, tagCommands(key, targets: targets)))
        list.append(.submenu(String(localized: "Priority"), priorityCommands(key, targets: targets)))
        if tab == .backlog {
            list.append(AtticMenuCommand(verbatim: String(localized: "Move to Now"), shortcut: AtticTaskShortcut.later,
                                         startsSection: !fourGroups) {
                menuCommand(key) { [weak model] targets in model?.moveToNow(targets) ?? .failed(.taskGone) }
            })
        } else if tab == .now {
            list.append(AtticMenuCommand(verbatim: String(localized: "Move to Backlog"), shortcut: AtticTaskShortcut.later,
                                         startsSection: !fourGroups) {
                menuCommand(key) { [weak model] targets in model?.moveToBacklog(targets) ?? .failed(.taskGone) }
            })
        }
        // Copy and Duplicate keep their keys (⌘C ⌘D) wherever they sit:
        // `AtticMenuCommand.command(for:in:)` reads submenus.
        let copy = AtticMenuCommand(verbatim: String(localized: "Copy"), shortcut: AtticTaskShortcut.copy, startsSection: true) {
            model.copy(menuTargets(key))
            pointer.endInvocation()
        }
        let duplicate = AtticMenuCommand(verbatim: String(localized: "Duplicate"), shortcut: AtticTaskShortcut.duplicate) {
            menuCommand(key) { [weak model] targets in model?.duplicate(targets) ?? .failed(.taskGone) }
        }
        if single {
            // More ›: Add Files… │ Copy, Duplicate │ Move Up, Move Down.
            // Add Files… is the plan's menu word for § 2.4's picker: a
            // task's files are its writing's. (Show Files went with the
            // files list: Accepted 2026-11-01 "Task rows: no paperclip
            // count".)
            var more: [AtticMenuCommand] = []
            if tab != .done {
                if opensTaskNotes, let choose = model.services.chooseFilesForNote {
                    more.append(AtticMenuCommand(verbatim: String(localized: "Add Files…")) {
                        choose(menuRowID(key))
                    })
                }
            }
            more += [copy, duplicate]
            // Reorder (round 10): the same rule as ⌘↑ ⌘↓ and a drag.
            if tab != .done, unfinished {
                var up = AtticMenuCommand(verbatim: String(localized: "Move Up"), shortcut: AtticTaskShortcut.moveUp,
                                          startsSection: true) {
                    moveRow(menuRowID(key), by: -1)
                }
                if !canMove(id, by: -1) { up = up.disabled(because: String(localized: "Already at the top")) }
                var down = AtticMenuCommand(verbatim: String(localized: "Move Down"), shortcut: AtticTaskShortcut.moveDown) {
                    moveRow(menuRowID(key), by: 1)
                }
                if !canMove(id, by: 1) { down = down.disabled(because: String(localized: "Already at the bottom")) }
                more += [up, down]
            }
            list.append(.submenu(String(localized: "More"), startsSection: (tab != .now && tab != .backlog) || fourGroups, more))
        } else {
            list += [copy, duplicate]
        }
        // Remove from Tasks, then Delete, in the closing group. The shared
        // producer hides it for subtasks and bare tasks (no writing): the
        // build rules hide those commands rather than dim them.
        var closing: [AtticMenuCommand] = []
        if single, model.services.canRemoveFromTasks?(id) == true, let remove = model.services.removeFromTasks {
            closing = TaskNoteConversion.commands(taskID: id, hasWriting: true,
                isSubtask: store.listedRecord(withID: id)?.parentID != nil, add: {}, remove: { remove(id) })
        }
        if !closing.isEmpty { closing[0].startsSection = !fourGroups }
        list += closing
        list.append(AtticMenuCommand(verbatim: single ? String(localized: "Delete") : String(localized: "Delete \(targets.count) Tasks"),
                                     systemImage: "trash", shortcut: AtticTaskShortcut.delete, isDestructive: true,
                                     startsSection: closing.isEmpty && !fourGroups) {
            // A menu's Delete key equivalent never reaches past a field
            // that is typing (round 5, the owner's blocker).
            guard !AtticTextInput.ownsCurrentKey else { return }
            deleteAndMoveFocus(menuTargets(key))
        })
        return list
    }

    /// Date ▸: the quick days (one tick for one day: on a Sunday, Tomorrow
    /// and Next Week are the same Monday; only the first is ticked), then
    /// Pick a Date… and Clear Date in one closing group, worded as the date
    /// card is (Dropdown content: answers, owner, 2026-10-24, sheet 1).
    private func dateCommands(_ key: TasksRowID, targets: [UUID]) -> [AtticMenuCommand] {
        let choices = model.dateChoices
        let current = model.commonDueDay(targets)
        let ticked = choices.quick.first { $0.day == current }?.id
        var list = choices.quick.map { quick in
            AtticMenuCommand(verbatim: quick.menuTitle, state: quick.id == ticked ? .on : .off,
                             detail: choices.detail(for: quick.day)) {
                menuCommand(key) { [weak model] targets in model?.setDueDay(quick.day, for: targets) ?? .failed(.taskGone) }
            }
        }
        list.append(AtticMenuCommand(verbatim: String(localized: "Pick a Date…"), startsSection: true) {
            openMeta(.date, on: menuRowID(key), targets: menuTargets(key))
        })
        list.append(AtticMenuCommand(verbatim: String(localized: "Clear Date"), isDisabled: targets.allSatisfy { model.dueDay(of: $0) == nil }) {
            menuCommand(key) { [weak model] targets in model?.setDueDay(nil, for: targets) ?? .failed(.taskGone) }
        })
        return list
    }

    /// Tags ▸: the targets' tags, then the library's most used (twelve), a
    /// tick when every target has one and a dash when some do (review 17);
    /// All Tags… opens the searchable picker with every tag and creation.
    private func tagCommands(_ key: TasksRowID, targets: [UUID]) -> [AtticMenuCommand] {
        var list = model.tagChoices(for: targets).prefix(12).map { tag in
            AtticMenuCommand(verbatim: "#" + tag, state: model.tagState(tag, for: targets), swatch: tagColouring.hue(for: tag)) {
                menuCommand(key) { [weak model] targets in model?.toggleTag(tag, for: targets) ?? .failed(.taskGone) }
            }
        }
        list.append(AtticMenuCommand(verbatim: String(localized: "All Tags…"), startsSection: true) {
            openMeta(.tags, on: menuRowID(key), targets: menuTargets(key), newTag: true)
        })
        return list
    }

    /// Priority ▸: the priority picker's rows (Dropdown content: answers,
    /// owner, 2026-10-24, sheet 1): None, ↓ Low, ! Medium, !! High, the
    /// mark in its own column, with ⌥⌘0–3 (follow-up part 2), ticked when
    /// every target has it.
    private func priorityCommands(_ key: TasksRowID, targets: [UUID]) -> [AtticMenuCommand] {
        let priorities = Set(targets.compactMap { store.listedRecord(withID: $0)?.priority })
        return TaskPriority.choices.map { priority in
            AtticMenuCommand.priorityChoice(priority, isOn: priorities == [priority]) {
                menuCommand(key) { [weak model] targets in model?.setPriority(priority, for: targets) ?? .failed(.taskGone) }
            }
        }
    }

    /// A quick-look subtask's commands (round 10), one list for its keys,
    /// its right-click menu and its VoiceOver actions: done or not (Space),
    /// Rename (Return), Move Up and Down among the subtasks in its state
    /// (⌘↑ ⌘↓), Delete (⌫, to Recently Deleted). A failure shows under
    /// the parent row with Retry.
    func subtaskCommands(_ subtask: AtticSubtaskModel, of parentID: UUID,
                                 in shown: [AtticSubtaskModel]) -> [AtticMenuCommand] {
        let siblings = shown.filter { $0.isDone == subtask.isDone }
        let index = siblings.firstIndex { $0.id == subtask.id }
        let run: (@escaping () -> CommandOutcome) -> Void = { command in
            model.report(command(), on: parentID, retry: command)
        }
        // Make Checkbox (One item: owner answers, 2026-10-23, answer 3)
        // mirrors Make Subtask: the subtask goes into its item's writing.
        // No key of its own; ⌥⌘S stays Make Subtask's. Hidden where the
        // host has no task pages.
        var makeCheckbox: [AtticMenuCommand] = []
        if let make = model.services.makeCheckbox {
            makeCheckbox.append(AtticMenuCommand(verbatim: String(localized: "Make Checkbox")) {
                guard !AtticTextInput.ownsCurrentKey else { return }
                make(subtask.id)
            })
        }
        // The task menu's words (Dropdown content: answers, owner,
        // 2026-10-24, sheet 2): Complete and Edit Title, an icon on every
        // row. Complete, Edit Title │ Move Up, Move Down │ Move to Task…,
        // Make Standalone Task, Make Checkbox │ Delete.
        return [
            AtticMenuCommand(verbatim: subtask.isDone ? String(localized: "Mark as Not Done") : String(localized: "Complete"),
                             shortcut: AtticTaskShortcut.complete) {
                run { [weak model] in model?.toggleSubtask(subtask.id) ?? .failed(.taskGone) }
            },
            AtticMenuCommand(verbatim: String(localized: "Edit Title"), shortcut: AtticTaskShortcut.editTitle) {
                model.beginRenamingSubtask(subtask.id)
            },
            {
                let up = AtticMenuCommand(verbatim: String(localized: "Move Up"), shortcut: AtticTaskShortcut.moveUp,
                                          startsSection: true) {
                    run { [weak model] in model?.moveSubtask(subtask.id, by: -1) ?? .failed(.taskGone) }
                }
                return (index ?? 0) == 0 ? up.disabled(because: String(localized: "Already at the top")) : up
            }(),
            {
                let down = AtticMenuCommand(verbatim: String(localized: "Move Down"), shortcut: AtticTaskShortcut.moveDown) {
                    run { [weak model] in model?.moveSubtask(subtask.id, by: 1) ?? .failed(.taskGone) }
                }
                return index.map { $0 + 1 >= siblings.count } ?? true
                    ? down.disabled(because: String(localized: "Already at the bottom")) : down
            }(),
            // Control audit item 5: to another task, or a task of its own.
            AtticMenuCommand(verbatim: String(localized: "Move to Task…"), startsSection: true) {
                openMeta(.move, on: parentID, targets: [subtask.id])
            },
            AtticMenuCommand(verbatim: String(localized: "Make Standalone Task")) {
                run { [weak model, weak rowFocus] in
                    guard let model else { return .failed(.taskGone) }
                    let outcome = model.makeStandalone(subtask.id)
                    // The keyboard follows it without retaining the page.
                    if outcome.isApplied { rowFocus?.setValue(AtticRowFocusID(page: model.tab.rawValue, id: subtask.id)) }
                    return outcome
                }
            },
        ] + makeCheckbox + [
            AtticMenuCommand(verbatim: String(localized: "Delete"), shortcut: AtticTaskShortcut.delete, isDestructive: true,
                             startsSection: true) {
                guard !AtticTextInput.ownsCurrentKey else { return }
                run { [weak model] in model?.deleteSubtask(subtask.id) ?? .failed(.taskGone) }
            }
        ]
    }

    /// Move to Task…'s list, pointing at the subtask's line, while it is
    /// open on this row (control audit item 5). Choosing a task moves the
    /// subtask there and closes it; a failure stays in it with Retry.
    private func movePopover(parentID: UUID, open: TasksMetaPopover?) -> (id: UUID, popover: AtticAnchoredPopover)? {
        guard let open, open.kind == .move, let subtaskID = open.targets.first else { return nil }
        let popover = AtticAnchoredPopover(isPresented: metaBinding(.move, id: parentID, open: open)) {
            AnyView(
                VStack(alignment: .leading, spacing: 0) {
                    TaskMovePickerView(choices: model.moveChoices(forSubtask: subtaskID)) { destination in
                        if model.pickerChange(on: parentID, { model.moveSubtask(subtaskID, toTask: destination) }) {
                            metaPopover = nil
                            setFocus(parentID)
                        }
                    }
                    TasksPickerFailureLine(model: model, id: parentID) { metaPopover = nil }
                }

                .onDisappear { model.clearPickerFailure() }
            )
        }
        return (subtaskID, popover)
    }

    /// Whether ⌘↑ (-1) or ⌘↓ (1) can move the row within its group.
    private func canMove(_ id: UUID, by step: Int) -> Bool {
        guard model.reorders(on: model.tab), let task = store.record(withID: id), task.status != .done else { return false }
        // A task moves among what its date group shows (item 6; the
        // owner's panel design groups by date).
        let shown = shownGroup(of: task)
        guard let index = shown.firstIndex(of: id) else { return false }
        return shown.indices.contains(index + step)
    }

    /// ⌘↑ ⌘↓, Move Up and Move Down, VoiceOver's "Move up" and "Move
    /// down": within the task's group; at the group's edge the hint says
    /// why (review 10).
    private func moveRow(_ id: UUID, by step: Int) {
        guard !AtticTextInput.ownsCurrentKey else { return }
        pointer.endInvocation()
        // A sorted view has no place to move a task to (item 6): the hint
        // says how to get one.
        guard model.reorders(on: model.tab) else {
            showBoundaryHint(String(localized: "Choose Manual Order to reorder"))
            return
        }
        if atGroupEdge(id, step: step) {
            showBoundaryHint()
        } else if let task = store.record(withID: id) {
            // One place among the tasks its date group shows (a filter or
            // Find narrows it further).
            let shown = shownGroup(of: task)
            guard let index = shown.firstIndex(of: id), shown.indices.contains(index + step) else { return }
            let move = { [weak model] in
                guard let model else { return CommandOutcome.failed(.taskGone) }
                return model.moveVisible(id, toShownIndex: index + step, in: shown)
            }
            reorderWithoutCrossing { model.report(move(), on: id, retry: move) }
        } else {
            reorderWithoutCrossing {
                model.report(model.moveBy(id, offset: step), on: id) { [weak model] in model?.moveBy(id, offset: step) ?? .failed(.taskGone) }
            }
        }
    }

    /// The rows of `task`'s state in its date group, as the page shows
    /// them (item 6, the owner's panel design).
    private func shownGroup(of task: TaskRecord) -> [UUID] {
        model.shownGroup(of: task.id, status: task.status, on: model.tab)
    }

    /// Full animation: two rows that exchange places by sliding past each
    /// other cross while translucent, and their titles and circles collide
    /// (round 13, review 61). The rows take their new places at once and
    /// the two that moved dissolve in there; nothing travels through
    /// another row. Reduced motion already changes places at once.
    private func reorderWithoutCrossing(_ change: () -> Void) {
        guard !design.reduceMotion else { change(); return }
        let before = model.rows(for: model.tab).map(\.id)
        // The list's placement animation is off while `reorderFade` holds
        // rows, and both change in this one update.
        change()
        let after = model.rows(for: model.tab).map(\.id)
        reorderFade = Set(after.indices.filter { before.indices.contains($0) && before[$0] != after[$0] }.map { after[$0] })
        guard !reorderFade.isEmpty else { return }
        // A run-loop timer in the common modes, not a dispatch block: the
        // menu runs its command while it is still tracking, and a block
        // queued from there waited, leaving both rows hidden for good (CI
        // run 2's recording of a menu Move Down).
        let fade = $reorderFade
        let timer = Timer(timeInterval: 0.04, repeats: false) { _ in
            MainActor.assumeIsolated {
                // The selected spring, or the existing short fade under Reduced.
                let pops = !AtticMotionPreference.reducesMotion
                withAnimation(pops ? AtticMotionPreset.settle.animation(reduceMotion: false) : AtticMotionScale.exit) {
                    fade.wrappedValue = []
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The actions button and VoiceOver's "Show actions": the task's
    /// whole menu (for a selection, the selection's), under `anchor` or at
    /// the row.
    private func showActions(for id: UUID, anchor: NSView?, tab: TasksTab) {
        if !model.selection.contains(id) { model.selectOnly(id) }
        // The keyboard follows the row the menu is about, so the keys after
        // it act from there (round 12, CU bug 2).
        if focusedID != id, model.selection.count == 1 { setFocus(id) }
        presentMenu(taskCommands(id, tab: tab), at: TasksRowID(tab: tab, id: id), anchor: anchor)
    }

    /// Opens the row's native menu under `anchor`, or at the row's title
    /// line, as a context menu (its submenus placed as the right-click
    /// menu's are, PR prep P3).
    private func presentMenu(_ commands: [AtticMenuCommand], at id: TasksRowID, anchor: NSView?) {
        if let anchor, anchor.window != nil {
            AtticNativeMenu.popUpContextMenu(commands, in: anchor)
        } else if let view = pointer.view, let frame = pointer.frame(for: id) {
            AtticNativeMenu.popUpContextMenu(commands, in: view, at: CGPoint(x: frame.minX + TasksDesignMetrics.textX, y: frame.minY + AtticLayout.rowPitch))
        } else if let view = pointer.view {
            AtticNativeMenu.popUpContextMenu(commands, in: view, at: CGPoint(x: TasksDesignMetrics.textX, y: listTop))
        }
    }

    /// VoiceOver's "Change priority": the Priority choices at the row.
    private func showPriority(for id: UUID) {
        if !model.selection.contains(id) { model.selectOnly(id) }
        if focusedID != id, model.selection.count == 1 { setFocus(id) }
        let key = TasksRowID(tab: model.tab, id: id)
        presentMenu(priorityCommands(key, targets: model.targets(for: id)), at: key, anchor: nil)
    }

    /// The row a menu command acts from: always the menu's own row.
    private func menuRowID(_ row: TasksRowID) -> UUID { row.id }

    /// What a menu command acts on: the targets its opening press took on
    /// this row (the row, or the selection it was part of then), or, for a
    /// menu no press opened, the row's targets now (round 5, F2).
    private func menuTargets(_ row: TasksRowID) -> [UUID] {
        pointer.binding(for: row)?.targets ?? model.targets(for: row.id)
    }

    /// Runs a menu command on its targets; a failure shows under the menu's
    /// row with Retry (round 4: outcomes reach the UI). The command ends
    /// the binding: the next menu is bound by its own opening.
    private func menuCommand(_ row: TasksRowID, _ command: @escaping ([UUID]) -> CommandOutcome) {
        guard !AtticTextInput.ownsCurrentKey else { return }
        let targets = menuTargets(row)
        pointer.endInvocation()
        model.report(command(targets), on: row.id) { command(targets) }
    }

    /// A press, before SwiftUI sees it. A secondary click or Control-click
    /// on a row binds the menu about to open to that row, selecting it
    /// unless it is already part of the selection (as in Finder); any other
    /// press, or one outside the list, ends the previous binding.
    private func mousePressed(_ event: NSEvent) {
        // Gated before any selection, focus or drag state changes (round 12,
        // Astra): a page kept built behind Notes or Canvas, or hidden with
        // the panel, or a press in another window, takes nothing. The
        // monitor stays installed while the page is kept, so a right-click
        // in Notes over a hidden row's position selected that task and
        // bound a menu to it.
        guard model.isPageShown, !model.isHidden, let window = pointer.view?.window, window.isVisible,
              event.window === window else {
            pointer.endInvocation()
            return
        }
        tabTarget.cancel()
        dragSession.newPress()
        // A plain click in the list that no row takes (the space under the
        // rows, a day heading, Done's search) clears the selection and the
        // keyboard's row, as in a native list (round 5: the owner's Done
        // row stayed lit after a click elsewhere).
        let bandTop = TasksBottomBand.height(stack: bottomStack.height, bottomInset: bottomInset)
        // A plain click on the tabs' line (the search field, or back into
        // a search already open): no row stays lit (round 7, R3).
        if searchShown, event.type == .leftMouseDown,
           event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
           let point = pointer.location(of: event), point.y < viewportTop,
           // The owner's panel design: the search shares the header's line,
           // between the pin and the page switch (the shell's own controls).
           point.y > layout.chromeInsets.top, searchLineContains(x: point.x) {
            if !model.selection.isEmpty { model.clearSelection() }
            if focusedRow != nil {
                if Self.isOnSearchField(event, in: window, placeholder: model.searchPlaceholder(for: model.tab)) {
                    // A click on the query's own text, which the field
                    // takes with the click: the row lets go of the keyboard
                    // now, before it. Cleared through the focus state, the
                    // row's focus went after the click and took the
                    // keyboard from the field to the panel, so ↓ reached
                    // nothing (CU recheck 4b, P2).
                    focusedRow = nil
                    window.contentView?.layoutSubtreeIfNeeded()
                } else {
                    focusedRow = nil
                }
            }
        }
        if pointer.isPlainPressOutsideRows(event, tab: model.tab, top: viewportTop,
                                           bottomInset: bandTop) {
            if !model.selection.isEmpty { model.clearSelection() }
            if focusedRow != nil { focusedRow = nil }
        }
        // A press inside a row, a control in it too (its circle, its
        // subtask count, its date), or in the quick look open under it: the
        // cursor goes to that row, and the press selects nothing; a tap on
        // the row itself then selects, as before. A row that took focus
        // took the keyboard from any press inside it; the list keeps that:
        // the press claims the list target (nothing under the press is
        // focusable, so the press alone gives the target nothing). A
        // subtask line the press lands on takes the keyboard for itself,
        // and the cursor with it (`onFocusChange`).
        // Only a press that reaches the list: one on a view drawn over the
        // row (the shell's toast, the "+" card, a dropdown) is not the
        // row's, whatever frame lies under it (PR 71 review F2, P2-1).
        if let id = pointer.pressedRow(event, tab: model.tab, top: viewportTop, bottomInset: bandTop),
           rowFocus.reaches(event, tab: model.tab), id != model.editingTitleID {
            let row = AtticRowFocusID(page: model.tab.rawValue, id: id)
            if id != focusedID { cursorMoved(row, byMouse: true) }
            rowFocus.setValue(row)
        }
        // Only the rows' visible part: between the tabs' band and the
        // bottom stack's band (round 7, R4).
        pointer.press(event, tab: model.tab, below: viewportTop, aboveBottom: bandTop) { id in
            if !model.selection.contains(id) { model.selectOnly(id) }
            return model.targets(for: id)
        }
    }

    // MARK: - Keys

    /// The row the keys act from: the row that shows the keyboard, unless a
    /// programmatic selection (the actions menu, a restore) has since moved
    /// the selection elsewhere, in which case the selection wins so a key
    /// never acts from a stale row (round 12, CU bug 2). With no row focused,
    /// the one selected row.
    private func keyboardRow(visible: [UUID]) -> UUID? {
        model.keyboardRow(focused: focusedID, visible: visible)
    }

    /// The quick-look subtask that has the keyboard, with its parent row and
    /// its commands: the one answer to "does a subtask own this key", read
    /// from the focus the subtask line itself reports (Tab, a click).
    private func subtaskKeyboardOwner(visible: [UUID]) -> (parent: UUID, commands: [AtticMenuCommand])? {
        guard let focused = model.focusedSubtaskID else { return nil }
        let live = Set(visible)
        guard let row = model.rows(for: model.tab).first(where: { live.contains($0.id) && $0.subtasks.contains { $0.id == focused } }),
              let subtask = row.subtasks.first(where: { $0.id == focused }) else { return nil }
        return (row.id, subtaskCommands(subtask, of: row.id, in: row.subtasks))
    }

    /// The list's keys (spec § Keyboard map, Tasks row): ↑ ↓ move, ⇧↑ ⇧↓
    /// extend, ⌘↑ ⌘↓ reorder, Return edits the title, → and ← open and close
    /// the quick look, Esc closes it or clears a selection, ⌘A selects all,
    /// ⌘Z and ⇧⌘Z undo and redo. Space, ⇧Space, ⌘B, Delete and ⌘Return are
    /// the row's own (`AtticTaskKeys`).
    /// The cursor row's key (Space, ⇧Space, ⌘Return, Delete, ⌘B, ⌘C, ⌘D,
    /// ⇧⌘I), when the list holds the keyboard and the cursor is a row of
    /// the list shown, as the row's own handler answered it while the row
    /// held the keyboard. Return is the page's (it edits the title).
    private func rowKeyCommand(_ press: KeyPress, visible: [UUID]) -> (() -> KeyPress.Result)? {
        guard rowFocus.holds(model.tab), model.isPageShown,
              let cursor = model.keyboardFocus, cursor.page == model.tab.rawValue, visible.contains(cursor.id),
              let command = AtticTaskKeys.command(key: press.key, characters: press.characters,
                                                  modifiers: press.modifiers, listCommands: true),
              command != .editTitle else { return nil }
        let actions = actions(for: cursor.id, in: model.tab)
        guard AtticTaskKeys.offers(command, actions) else { return nil }
        return {
            AtticTaskKeys.perform(command, actions)
            return .handled
        }
    }

    private func pageKey(_ press: KeyPress) -> KeyPress.Result {
        #if DEBUG
        TasksPageRenderProbe.pageKeys += 1
        #endif
        // The shared card owns the keyboard even if its editor temporarily
        // loses first responder. In particular, Done must not turn its
        // draft's next letter into a new search.
        guard panelComposer?.isOpen() != true else { return .ignored }
        // A field that is typing keeps every key, ⌘Z included (round 5:
        // the owner's Backspace in the tag picker deleted the task).
        guard !AtticTextInput.hasKeyboard else { return .ignored }
        let modifiers = press.modifiers.intersection([.command, .shift, .option, .control])
        if press.key == KeyEquivalent("z") || press.characters.lowercased() == "z" {
            // ⌘Z with no field typing: the Tasks history (Astra 23). The
            // window's undo manager is never called from here.
            if modifiers == .command { model.undo(); return .handled }
            if modifiers == [.command, .shift] { model.redo(); return .handled }
        }
        // Typing on Done faster than the search field takes the keyboard
        // (it appears, then focuses): the letters join the query, never
        // lost (round 8, CI run 3: "inv" became "i").
        if searchFocused, model.isPageShown, modifiers.isEmpty || modifiers == .shift,
           Self.startsSearch(press.characters) {
            let text = model.searchQuery(for: model.tab) + press.characters
            if model.tab == .done { model.typeDoneSearch(text) }
            else { model.setSearchQuery(text, for: model.tab) }
            return .handled
        }
        // Every editor keeps its own keys (review 8): the title, a new
        // subtask, the add bar and Done's search.
        guard model.editingTitleID == nil, model.newSubtaskParentID == nil, model.renamingSubtaskID == nil,
              !addBarFocused, !searchFocused else { return .ignored }
        // Typing on the Done page starts a search there (owner item 17):
        // the letter is the query's first, the field takes the tabs' line.
        // Now and Later open Find with ⌘F or the magnifier only (item 6):
        // their letters may be a draft reaching the add bar a moment late.
        if model.tab == .done, model.isPageShown, modifiers.isEmpty || modifiers == .shift, Self.startsSearch(press.characters) {
            model.typeDoneSearch(press.characters)
            beginSearch()
            return .handled
        }
        let visible = visibleIDs()
        // The focused row, or the one selected row when the keyboard is
        // elsewhere in the page (a click on a row in a panel that was not
        // key yet can leave focus on the page's first control).
        var current = keyboardRow(visible: visible)
        // A subtask that has the keyboard (Tab, a click) owns its keys, ahead
        // of its parent's: SwiftUI hands a key to this page's handler before
        // the focused subtask's own, so ⌘↑ ⌘↓ and Return would otherwise move
        // and rename the parent (round 13). Any other key acts from the
        // parent, as ↑ ↓ and Esc always did.
        if let owner = subtaskKeyboardOwner(visible: visible) {
            if AtticMenuCommand.performSubtaskKey(key: press.key, characters: press.characters,
                                                  modifiers: press.modifiers, in: owner.commands) == .handled { return .handled }
            current = owner.parent
        } else if let command = rowKeyCommand(press, visible: visible) {
            // The cursor row's own keys (list-owned-focus.md §2.3): the
            // row takes no focus, so the list answers them for it, on the
            // rows the row's own handler acted on (`actions(for:in:)`).
            return command()
        }
        switch press.key {
        case .downArrow, .upArrow:
            let step = press.key == .downArrow ? 1 : -1
            guard let current, let index = visible.firstIndex(of: current) else {
                let first = step > 0 ? visible.first : visible.last
                // The selection first, then the cursor (§2.2).
                if let first { model.selectOnly(first) }
                setFocus(first)
                focusTracker.noteKeyboardNavigation()
                return .handled
            }
            if modifiers == .command {
                // The same rule as a drag (review 10): a task moves within
                // its group; at the group's edge the hint says why.
                guard model.tab != .done else { return .handled }
                moveRow(current, by: step)
                return .handled
            }
            let next = visible[min(max(index + step, 0), visible.count - 1)]
            // The selection first, then the cursor (§2.2): the cursor's
            // stamp is the selection's revision after the move.
            if modifiers == .shift {
                model.extendSelection(to: next, visible: visible, from: current)
            } else {
                model.selectOnly(next)
            }
            setFocus(next)
            return .handled
        case .return where modifiers.isEmpty:
            // Done's rows too (round 10).
            guard let current else { return .ignored }
            model.beginEditingTitle(current)
            return .handled
        case .rightArrow where modifiers.isEmpty:
            guard let current, model.tab != .done else { return .ignored }
            model.setExpanded(current, true)
            return .handled
        case .leftArrow where modifiers.isEmpty:
            guard let current, model.expanded.contains(current) else { return .ignored }
            model.setExpanded(current, false)
            return .handled
        case .escape:
            return handleEscape(visible: visible, current: current) ? .handled : .ignored
        default:
            if modifiers == .command, press.characters.lowercased() == "a", let first = visible.first, let last = visible.last {
                model.selectOnly(first)
                model.extendSelection(to: last, visible: visible)
                return .handled
            }
            return .ignored
        }
    }

    /// A key that starts a Done search: one printable character, not a
    /// space (Space completes) and not a function key (arrows, Page Up).
    nonisolated static func startsSearch(_ characters: String) -> Bool {
        guard characters.count == 1, let character = characters.first, !character.isWhitespace, !character.isNewline else { return false }
        return character.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }

    // MARK: - Drag

    /// A row's height as laid out (its quick look, an error or an editor
    /// under it included; round 4), or, before it has been laid out, from
    /// what it shows: 34 pt, 48 with a details line, plus the quick look.
    static var dragHeightLookupVisits = 0
    func rowHeight(_ id: UUID, in tab: TasksTab) -> CGFloat {
        if dragSession.geometryTab == tab, let height = dragSession.geometry?.height(id) { return height }
        if let measured = pointer.frame(for: TasksRowID(tab: tab, id: id))?.height, measured > 0 { return measured }
        guard let row = model.rows(for: tab).first(where: { Self.dragHeightLookupVisits += 1; return $0.id == id }) else { return AtticLayout.rowPitch }
        return estimatedHeight(row)
    }

    private func estimatedHeight(_ row: TasksListRow) -> CGFloat {
        let id = row.id
        var height = TasksRowDesign.height(twoLine: row.model.hasDetails,
                                           tiles: !row.model.tileFiles.isEmpty && row.status != .done)
        if model.expanded.contains(id), row.status != .done {
            height += CGFloat(row.subtasks.count + 1) * AtticLayout.subtaskPitch + AtticQuickLookMetrics.bottomPadding
        }
        return height
    }

    /// A drag began: common-mode timers read queued Escape during SwiftUI
    /// mouse tracking and scroll the list near its edges.
    func prepareDragGeometry(group: [UUID], tab: TasksTab) -> TasksDragGeometry {
        let rows = Dictionary(uniqueKeysWithValues: model.rows(for: tab).map { ($0.id, $0) })
        return TasksDragGeometry(group: group) { id in
            if let measured = pointer.frame(for: TasksRowID(tab: tab, id: id))?.height, measured > 0 { return measured }
            return rows[id].map { estimatedHeight($0) } ?? AtticLayout.rowPitch
        }
    }

    private func beginDragSession(in tab: TasksTab) {
        dragSession.cancellation.begin(in: pointer.view?.window) { cancelDrag(returning: true) }
        dragSession.geometryTab = tab
        if let current = drag { dragSession.geometry = prepareDragGeometry(group: current.group, tab: tab) }
        dragSession.cachedScrollView = nil
        dragSession.timer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { dragTick(in: tab) }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragSession.timer = timer
    }

    private func dragTick(in tab: TasksTab) {
        guard let current = drag, !dragSession.isCancelled else { return }
        // Out of the panel's window, the reorder becomes a drag to another
        // app (owner-approved, 2026-10-01): a copy as text, nothing moves.
        if let location = dragSession.location, let view = pointer.view, let window = view.window,
           Self.leavesPanel(view.convert(location, to: nil), in: window) {
            beginDragOut(current, at: location)
            return
        }
        guard let location = dragSession.location,
              let scrollView = listScrollView(at: location) else { return }
        let step = TasksDragSession.autoScrollStep(
            y: location.y, top: listTop,
            bottom: (pointer.view?.bounds.height ?? 0) - bottomClearance
        )
        guard step != 0 else { return }
        let clip = scrollView.contentView
        let maxY = max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        var origin = clip.bounds.origin
        let before = origin.y
        origin.y = min(max(origin.y + step, -clip.contentInsets.top), maxY)
        let moved = origin.y - before
        guard moved != 0 else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
        var next = current
        next.scrolled += moved
        let total = dragSession.translation + next.scrolled
        // The list moved under the pointer: it may be over another day now.
        let crossing = updateDayDrop(for: current.id, in: tab, at: location)
        next.targetIndex = crossing ? current.startIndex : TasksReorderCell<EmptyView, EmptyView>.target(
            start: current.startIndex, translation: total, group: current.group, heights: { rowHeight($0, in: tab) }, geometry: dragSession.geometry
        )
        drag = next
    }

    /// Whether a row's drag reorders (Now's and Later's manual order) or
    /// only carries it out of the panel (a sorted view, Done).
    nonisolated static func reorders(tab: TasksTab, manual: Bool) -> Bool {
        tab != .done && manual
    }

    /// Whether a window point is outside the panel's visible surface (its
    /// window's frame without the transparent shadow margin).
    static func leavesPanel(_ windowPoint: CGPoint, in window: NSWindow) -> Bool {
        let screen = window.convertPoint(toScreen: windowPoint)
        let surface = (window as? AtticPanel)?.visibleContentFrame ?? window.frame
        return !surface.contains(screen)
    }

    /// The reorder left the panel: it ends where it started (nothing moves),
    /// and the dragged tasks (the whole selection when the row is part of
    /// it) go on as a copy, as text, Markdown and RTF.
    private func beginDragOut(_ current: TasksDrag, at location: CGPoint) {
        let ids = model.selection.contains(current.id) && model.selection.count > 1 ? model.orderedSelection() : [current.id]
        let export = model.export(ids)
        // O14-11: the drag carries the lifted card itself (one task), from
        // where it lies, and the panel's card stays until the system's
        // image is over it: one continuous motion out of the panel.
        let card = ids.count == 1 ? dragOutCard(for: current.id) : nil
        if card != nil { pointer.liftedCard.holdForHandOff() }
        cancelDrag()
        // AppKit owns Escape after the hand-off to its native session.
        dragSession.cancellation.end()
        guard let export, let view = pointer.view else {
            pointer.liftedCard.releaseHandOff()
            return
        }
        if let start = pointer.startDragOut {
            pointer.liftedCard.releaseHandOff()
            start(export, location)
            return
        }
        if card != nil { dragOutRow = TasksRowID(tab: current.tab, id: current.id) }
        TasksDragOut.begin(export, count: ids.count, from: view, at: location, card: card,
                           files: store.taskImageFiles) { [dragSession] in
            // The drag ate the button's release: the next press starts afresh.
            dragSession.end()
        }
    }

    /// The lifted card as the drag out carries it: its picture, where it
    /// lies in the page, and where its row is on screen for a cancelled
    /// drop to spring back to.
    private func dragOutCard(for id: UUID) -> TasksDragOut.Card? {
        guard let lift = pointer.liftedCard.lift, lift.id == id, let view = pointer.view, let window = view.window,
              let images = pointer.liftedCard.snapshot?(lift, window.backingScaleFactor) else { return nil }
        let room = TasksDragOut.Card.Images.room
        let frame = Self.dragOutImageFrame(lift, imageSize: images.shadowed.size)
        let row = TasksRowID(tab: lift.tab, id: id)
        let liftedCard = pointer.liftedCard
        return TasksDragOut.Card(
            images: images, frame: frame,
            home: { [pointer, weak view] in
                // The row where it is now (the list may have moved), on screen.
                guard let view, let window = view.window, window.isVisible, let rowFrame = pointer.frame(for: row) else { return nil }
                let image = CGRect(x: rowFrame.minX - room, y: rowFrame.minY - room, width: frame.width, height: frame.height)
                return window.convertToScreen(view.convert(image, to: nil))
            },
            reduceMotion: design.reduceMotion,
            handOff: { liftedCard.releaseHandOff() },
            // Home (or dropped): the row takes the card's place.
            settled: { [$dragOutRow] in
                if $dragOutRow.wrappedValue == row { $dragOutRow.wrappedValue = nil }
            }
        )
    }

    /// The image carried from the page into the native drag, in page space.
    static func dragOutImageFrame(_ lift: TasksLiftedCard.Lift, imageSize: CGSize) -> CGRect {
        let room = TasksDragOut.Card.Images.room
        return CGRect(x: lift.x - room, y: lift.y - room,
                      width: imageSize.width, height: imageSize.height)
    }

    /// The list's scroll view under a page point (the page's current tab).
    private func listScrollView(at point: CGPoint) -> NSScrollView? {
        guard let page = pointer.view else { return nil }
        return dragSession.scrollView(at: point, in: page)
    }

    /// Cancels the drag in progress: the row settles back, the neighbours
    /// return, and its release commits nothing.
    ///
    /// `returning` (an Escape or a lost key, the page on screen): the card
    /// goes home the way a drop lands (O5-03). The rows below give its place
    /// back on the same spring while the row stays hidden, and the row (with
    /// its open subtasks) is drawn again only once they are home, so the
    /// following rows never draw over its subtasks. Otherwise (the page or
    /// panel going, a drag out, Calm) it is at once. A landing already on
    /// its way (a release, or a return) is left to finish.
    private func cancelDrag(returning: Bool = false) {
        guard let current = drag else { return }
        if returning, current.landing { return }
        // The row goes back to its own day: no target, no drop days.
        endDayDrop()
        dragSession.cancel()
        dragSession.timer?.invalidate()
        dragSession.timer = nil
        guard returning, !design.reduceMotion, let lift = pointer.liftedCard.lift, lift.id == current.id,
              pointer.view?.window?.isVisible == true, model.isPageShown, model.tab == current.tab else {
            drag = nil
            pointer.liftedCard.end()
            return
        }
        var home = current
        home.targetIndex = current.startIndex
        home.landing = true
        drag = home
        let y = TasksLiftedCard.landing(of: home, originY: lift.origin.minY, heights: { rowHeight($0, in: current.tab) })
        withAnimation(AtticMotionPreset.settle.animation(reduceMotion: false)) {
            pointer.liftedCard.land(at: y)
        } completion: {
            // Only the return that settled (a new press may have begun).
            guard drag?.id == current.id, drag?.landing == true, drag?.targetIndex == current.startIndex else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                drag = nil
                pointer.liftedCard.end()
            }
        }
    }

    /// The lifted card: the row as it is, never interactive.
    @ViewBuilder
    private func liftedCardRow(_ lift: TasksLiftedCard.Lift) -> some View {
        // Done's rows are its log's (a drag out of Done lifts one too).
        let rows = lift.tab == .done ? model.doneDays().flatMap(\.rows) : model.rows(for: lift.tab)
        if let row = rows.first(where: { $0.id == lift.id }) {
            AtticTaskRow(model: row.model, isSelected: model.selection.contains(lift.id),
                         selectionRun: .single, actions: actions(for: lift.id, in: lift.tab), onToggleExpanded: {})
        }
    }

    /// The drop: the card settles into the gap the neighbours opened (the
    /// Lively settle; at once when motion is reduced), then the move is
    /// one step, committed with nothing animating, so the row appears
    /// exactly where the card lies. The lift clears whether the save works
    /// or not.
    private func finishDrag(_ finished: TasksDrag) {
        // The keyboard comes to the moved row, so ⌘Z (and Esc) reach the
        // list right after a drop.
        setFocus(finished.id)
        // Released in another day (Adaptive picks): the date changes there.
        // Only Now's manual order, read now: a sorted view never moves a row.
        let dayDrop = finished.tab == .now && model.reorders(on: .now) ? pointer.dayDrop.target : nil
        let commit = {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                drag = nil
                pointer.liftedCard.end()
                // The drop days fold away as the row takes its new place.
                endDayDrop(animated: false)
                if let dayDrop {
                    let move = { [weak model] in model?.moveToDay(finished.id, dayDrop) ?? CommandOutcome.failed(.taskGone) }
                    let moved = model.report(move(), on: finished.id, retry: move)
                    if moved.isApplied { AtticHaptics.tick(enabled: design.hapticsEnabled); AtticSounds.play(.dropped) }
                } else if finished.targetIndex != finished.startIndex {
                    // A filter or Find: among the rows shown (item 6).
                    // Among the rows shown: a filter, Find or a date group (item 6).
                    let narrowed = true
                    let move = { [weak model] in
                        guard let model else { return CommandOutcome.failed(.taskGone) }
                        return narrowed ? model.moveVisible(finished.id, toShownIndex: finished.targetIndex, in: finished.group)
                                 : model.move(finished.id, toGroupIndex: finished.targetIndex)
                    }
                    let moved = model.report(move(), on: finished.id, retry: move)
                    // The tick confirms a move that saved, never a failed one.
                    if moved.isApplied { AtticHaptics.tick(enabled: design.hapticsEnabled); AtticSounds.play(.dropped) }
                }
            }
        }
        guard !design.reduceMotion, let lift = pointer.liftedCard.lift, lift.id == finished.id else {
            commit()
            return
        }
        var landing = finished
        landing.scrolled = drag?.id == finished.id ? (drag?.scrolled ?? finished.scrolled) : finished.scrolled
        landing.landing = true
        drag = landing
        var y = TasksLiftedCard.landing(of: landing, originY: lift.origin.minY, heights: { rowHeight($0, in: finished.tab) })
        if let dayDrop {
            // Into the gap at the drop line; a row leaving from above it
            // gives its own place back first.
            let above = (pointer.frame(for: TasksRowID(tab: finished.tab, id: finished.id))?.minY ?? lift.origin.minY) < dayDrop.lineY
            y = dayDrop.lineY - (above ? lift.origin.height : 0)
        }
        withAnimation(AtticMotionPreset.settle.animation(reduceMotion: false)) {
            pointer.liftedCard.land(at: y)
        } completion: {
            // Only the drag that landed (a new press may have begun).
            guard drag?.id == finished.id, drag?.landing == true else { return }
            commit()
        }
    }

    // MARK: - Drag into another day (Adaptive picks, 2026-11-01)

    /// A row lifted on Now's manual order: Today and Tomorrow show as
    /// empty headers if no task is due on them, to drop under.
    private func beginDayDrop(in tab: TasksTab) {
        pointer.dayDrop.set(nil)
        guard tab == .now, model.reorders(on: tab), !model.dayDragLive else { return }
        withAnimation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.settle.animation(reduceMotion: false)) {
            model.dayDragLive = true
        }
    }

    /// The drag ended or went back: no target, and the drop days fold away.
    private func endDayDrop(animated: Bool = true) {
        pointer.dayDrop.set(nil)
        guard model.dayDragLive else { return }
        withAnimation(animated && !design.reduceMotion ? AtticMotionPreset.settle.animation(reduceMotion: false) : nil) {
            model.dayDragLive = false
        }
    }

    /// Whether the pointer at `location` is in another day that takes the
    /// dragged row; the target (its header's mark, the drop line) follows.
    /// The sort is read at the drag, never the value captured when the
    /// list built the cell (a cell kept from before a sort change can
    /// still hold the manual order's): a sorted view must never move a
    /// row into another day (CI run 41323778515).
    private func updateDayDrop(for id: UUID, in tab: TasksTab, at location: CGPoint) -> Bool {
        let target = tab == .now && model.reorders(on: tab) && !dragSession.isCancelled
            ? dayDropTarget(for: id, at: location) : nil
        pointer.dayDrop.set(target)
        return target != nil
    }

    /// Where the dragged row would land in the day under the pointer, from
    /// Now's drawn groups and the frames their headers and rows reported.
    private func dayDropTarget(for id: UUID, at location: CGPoint) -> TasksDayDrop? {
        let sections = model.sections(for: .now)
        guard let own = sections.groups.first(where: { $0.ids.contains(id) }),
              let status = (sections.groupRows[own.key] ?? []).first(where: { $0.id == id })?.status else { return nil }
        let time = { (id: UUID) in store.record(withID: id)?.dueTimeMinutes }
        let days = sections.groups.map { group in
            TasksDayDropFinder.Day(
                key: group.key, kind: group.kind, header: pointer.headerFrame(for: group.key),
                rows: (sections.groupRows[group.key] ?? []).filter { $0.id != id }.map { row in
                    TasksDayDropFinder.Row(id: row.id, status: row.status, time: time(row.id),
                                           frame: pointer.frame(for: TasksRowID(tab: .now, id: row.id)))
                })
        }
        return TasksDayDropFinder.target(at: location.y, dragged: .init(id: id, status: status, time: time(id), frame: nil),
                                         ownKey: own.key, days: days, today: model.dateChoices.today)
    }

    /// ⌘↑ ⌘↓ at the first or last place of a group, with the neighbouring
    /// group right there: started and not started tasks stay apart.
    private func atGroupEdge(_ id: UUID, step: Int) -> Bool {
        guard model.tab != .done else { return false }
        let rows = model.rows(for: model.tab)
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        let neighbour = index + step
        guard rows.indices.contains(neighbour) else { return false }
        // A date group's edge is an edge too (the owner's panel design).
        if model.groupKey(of: rows[neighbour].id, on: model.tab) != model.groupKey(of: id, on: model.tab) { return true }
        return rows[neighbour].status != rows[index].status && rows[neighbour].status != .done && rows[index].status != .done
    }

    /// "Started tasks stay together" for two seconds (review 10), or why a
    /// sorted view does not reorder (item 6).
    private func showBoundaryHint(_ message: String = String(localized: "Started tasks stay together")) {
        boundaryHintTask?.cancel()
        boundaryHintText = message
        withAnimation(AtticMotionPreset.popover.animation(reduceMotion: design.reduceMotion)) { boundaryHint = true }
        AccessibilityNotification.Announcement(message).post()
        boundaryHintTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(AtticMotionPreset.popover.leaveAnimation(reduceMotion: design.reduceMotion)) { boundaryHint = false }
        }
    }

    // MARK: - Files

    /// The row a file over `point` (the page's space) would land on: one
    /// of the page shown, in the lists' band (not under the tabs or the
    /// bottom stack). Done's rows take no files.
    private func fileDropTarget(at point: CGPoint) -> UUID? {
        guard model.tab != .done, let height = pointer.view?.bounds.height,
              pagerBand.contains(point, height: height, stackHeight: bottomStack.height) else { return nil }
        return pointer.fileDropRow(at: point, in: model.tab, eligible: model.eligibleRowIDs(for: model.tab))
    }

    /// The add bar's band (O17-06): from the panel's bottom edge to the top
    /// of the bottom stack, where files dropped wait for the new task.
    private func composerDropZone(contains point: CGPoint) -> Bool {
        guard let height = pointer.view?.bounds.height else { return false }
        return point.y >= height - TasksBottomBand.height(stack: bottomStack.height, bottomInset: bottomInset) && point.y <= height
    }

    /// Where a file dropped on a row settles (O17-13), in the page's
    /// space: the files list's icon column. With the list open, the line
    /// the new file takes (where "Attach file…" is now, the list's last);
    /// closed, the row's last line, over which the list opens. Pure, tested.
    nonisolated static func dropLandingSlot(rowFrame: CGRect) -> CGRect {
        let pitch = AtticLayout.subtaskPitch
        let side = AtticQuietActionMetrics.iconSlot
        let lineTop = max(rowFrame.minY, rowFrame.maxY - pitch)
        return CGRect(x: rowFrame.minX + TasksDesignMetrics.textX, y: lineTop + (pitch - side) / 2, width: side, height: side)
    }

    /// Finder files and another task's file tile both copy onto a row.
    /// The store verifies each in-app source and rejects a self-copy.
    static func canAcceptDrop(_ content: TaskDropContent, onto id: UUID, store: TaskStore) -> Bool {
        guard store.attachmentOwnerRecordID(for: id) != nil else { return false }
        return content == .files || content == .attachmentCard
    }

    /// The row among `ids` on `tab`'s page whose frame holds `point` (pure,
    /// tested). Frames are keyed by page and task: a task drawn on two
    /// pages is two rows, and only the page shown answers (round 12).
    static func row(at point: CGPoint, frames: [TasksRowID: CGRect], tab: TasksTab, among ids: Set<UUID>) -> UUID? {
        frames.first { $0.key.tab == tab && ids.contains($0.key.id) && $0.value.contains(point) }?.key.id
    }

    private func attachDroppedFiles(_ content: TaskDropContent, _ providers: [NSItemProvider], to id: UUID) {
        fileDropRow = nil
        guard let owner = store.attachmentOwnerRecordID(for: id) else { return }
        if content == .attachmentCard {
            Task { @MainActor in
                guard let ids = await store.attachCopies(to: owner, of: {
                    try await TaskDroppedAttachmentCards.sources(from: providers, in: store)
                }) else { return }
                AtticSounds.play(.attached)
                let title = store.record(withID: owner)?.title ?? ""
                AccessibilityNotification.Announcement(
                    ids.count == 1 ? String(localized: "Added 1 file to \(title)") : String(localized: "Added \(ids.count) files to \(title)")
                ).post()
            }
            return
        }
        // Phase 3: dropped files go into the task's note, created by the
        // drop when it has none (`p3-22` row 4). The row stays where it is.
        if content == .files, let addToNote = model.services.addFilesToTaskNote {
            Task { @MainActor in
                guard let staging = try? await TaskDroppedFiles.stage(providers) else { return }
                addToNote(owner, staging)
            }
            return
        }
        guard content == .files else { return }
        Task { @MainActor in
            // What arrived shows as the row's tiles.
            guard let ids = await store.attachStagedFiles(to: owner, stage: { try await TaskDroppedFiles.stage(providers) }) else { return }
            AtticSounds.play(.attached)
            let title = store.record(withID: owner)?.title ?? ""
            AccessibilityNotification.Announcement(
                ids.count == 1 ? String(localized: "Added 1 file to \(title)") : String(localized: "Added \(ids.count) files to \(title)")
            ).post()
        }
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(alignment: .leading, spacing: AtticSpacing.s8) {
            if model.failedSave == .paste {
                AtticErrorLine(message: String(localized: "Not saved"), onRetry: { model.retryPaste() })
            }
            if boundaryHint {
                TasksBoundaryHint(text: boundaryHintText)
                    .transition(AtticMotionPreset.popover.transition(reduceMotion: design.reduceMotion))
            }
            // A paste offer owns the area over the bar while it asks.
            if let offer = model.pasteOffer {
                pasteOfferBar(offer)
                    .frame(maxWidth: .infinity)
                    .transition(AtticMotionPreset.popover.transition(reduceMotion: design.reduceMotion))
            }
            // The bottom bar (Accepted 2026-10-29/30): the page switch, the
            // tag bar and "+", which opens into the add field. Two or more
            // selected (T2, Accepted 2026-11-01): the selection bar takes
            // the tag bar's place instead of stacking over it.
            TasksBottomBar(text: model.addBarState, addFocused: addBarFocused, tab: model.tab,
                           tags: model.tagChips(), tagPicks: model.tagPicks(on: model.tab),
                           onSelectTag: {
                               IdleLatencyTrace.controlDispatched(.tagFilter)
                               model.chooseTagChip($0)
                           }, onTagMatch: { model.setTagMatch($0) }, onPlus: {
                               IdleLatencyTrace.controlDispatched(.addBarFocus)
                               // A new task starts with the picked tags (and
                               // In Progress while that filter is on), so it
                               // doesn't vanish as you make it (13 Nov).
                               model.startDraftFromFilter()
                               if let panelComposer { panelComposer.open(on: .tasks(model.tab)) } else { addBarFocused = true }
                           }, selectionBar: selectionBarShown ? AnyView(selectionBar) : nil) {
                addBar
            }
        }
        // The lists' clearance changes only past the room always kept for
        // the strip (a selection bar, a paste offer): the strip appearing
        // with the first keystroke never re-lays the lists.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            bottomStack.height = height
            let clearance = max(height, TasksViewport.reservedStack)
            if bottomControlsHeight != clearance { bottomControlsHeight = clearance }
        }
        .padding(.horizontal, max(AtticSpacing.panelMargin, layout.chromeInsets.leading))
        .padding(.bottom, bottomInset)
        .animation(AtticMotionPreset.popover.animation(reduceMotion: design.reduceMotion, showing: model.selection.count > 1),
                   value: model.selection.count > 1)
        .animation(AtticMotionPreset.popover.animation(reduceMotion: design.reduceMotion, showing: model.pasteOffer != nil),
                   value: model.pasteOffer)
        .onChange(of: model.selection.count > 1) { _, _ in PerformanceSignposts.watchFrames("SelectionBarMotion", seconds: 0.35) }
    }

    /// The add bar always adds (Direction A): on Done it adds to Now; the
    /// Done log's search is a field at the top of its list. Its strip and
    /// suggestions belong to it (review 14).
    private var addBar: some View {
        TasksAddBar(model: model, text: model.addBarState, isFocused: $addBarFocused, editor: addBarEditor,
                    showsStrip: model.pasteOffer == nil, dropTargeted: composerDropTargeted,
                    pickerOpen: $composerPickerOpen, leave: leaveAddBar,
                    added: { _ in }, tab: { backward in
                        addBarFocused && tabPressed(backward: backward)
                    })
    }


    /// Esc in the add bar with nothing of its own to
    /// close: the keyboard leaves the field. The next Esc reaches the panel,
    /// which hides (spec § Keyboard map).
    private func leaveAddBar() -> Bool {
        guard addBarFocused else { return false }
        addBarFocused = false
        return true
    }

    private func pasteOfferBar(_ offer: TaskPasteOffer) -> some View {
        let height = AtticControlSize.smallHeight + AtticControlSize.capsuleInset * 2
        return HStack(spacing: AtticSelectionBarMetrics.controlSpacing) {
            AtticSmallButton(systemName: nil, title: "Add \(offer.lineCount) tasks", label: "Add \(offer.lineCount) tasks") {
                model.acceptPaste(asOne: false)
            }
            AtticSmallButton(systemName: nil, title: "Add as one task", label: "Add as one task") {
                model.acceptPaste(asOne: true)
            }
            AtticSmallButton(systemName: "xmark", label: "Cancel") { model.dismissPasteOffer() }
        }
        .padding(AtticControlSize.capsuleInset)
        .frame(height: height)
        .atticRaisedMaterial(cornerRadius: AtticRadius.control(height: height), interactive: false, edgeLight: true)
    }

    /// The selection bar's turn in the tag bar's place (T2): two or more
    /// selected on Now or Later, with no paste offer and the add field not
    /// in use.
    private var selectionBarShown: Bool {
        model.selection.count > 1 && model.tab != .done && !addBarFocused && model.pasteOffer == nil
    }

    private var selectionBar: some View {
        let ids = model.orderedSelection()
        let count = ids.count
        let first = ids.first
        // Moving off the page ends the selection (computer-use bug 5):
        // Later and Now go through the moves, which clear it and confirm
        // with an Undo toast.
        // A failure shows under the first selected row, with Retry.
        let move: (TaskStatus) -> Void = { status in
            guard let first else { return }
            if status == .backlog, model.tab != .backlog {
                reportAcknowledged(on: first, retry: { model.moveToBacklog(ids) },
                                   start: { done in model.moveToBacklogAcknowledged(ids, settled: done) })
            } else if status == .todo, model.tab == .backlog {
                reportAcknowledged(on: first, retry: { model.moveToNow(ids) },
                                   start: { done in model.moveToNowAcknowledged(ids, settled: done) })
            } else {
                reportAcknowledged(on: first, retry: { model.setStatus(status, for: ids) },
                                   start: { done in model.setStatusAcknowledged(status, for: ids, settled: done) })
            }
        }
        // Each button says what it does and to how many (tooltip and
        // VoiceOver, review UX 4). Its choices are read as the menu opens.
        return AtticSelectionBar(count: count, actions: [
            .init(systemName: "checkmark.circle", label: "Set state of \(count) tasks", handler: {}, menu: {
                let states = Set(ids.compactMap { store.record(withID: $0)?.status })
                return [TaskStatus.todo, .inProgress, .done, .backlog].map { status in
                    AtticMenuCommand(verbatim: status.menuTitle, state: states == [status] ? .on : .off) { move(status) }
                }
            }),
            .init(systemName: "exclamationmark", label: "Set priority of \(count) tasks", handler: {}, menu: {
                let priorities = Set(ids.compactMap { store.record(withID: $0)?.priority })
                // Ticked when every selected task has it, as the tags are.
                return TaskPriority.choices.map { priority in
                    AtticMenuCommand.priorityChoice(priority, isOn: priorities == [priority]) {
                        guard let first else { return }
                        reportAcknowledged(on: first, retry: { model.setPriority(priority, for: ids) },
                                           start: { done in model.setPriorityAcknowledged(priority, for: ids, settled: done) })
                    }
                }
            }),
            // Round 10: Date and every tag (search, creation, mixed states)
            // as the row pickers show them, for the whole selection.
            .init(systemName: "calendar", label: "Set date of \(count) tasks", handler: { selectionPicker = .date },
                  popover: AtticAnchoredPopover(isPresented: selectionPickerBinding(.date), content: {
                      AnyView(selectionDatePicker(ids))
                  })),
            .init(systemName: "number", label: "Tag \(count) tasks", handler: { selectionPicker = .tags },
                  popover: AtticAnchoredPopover(isPresented: selectionPickerBinding(.tags), content: {
                      AnyView(selectionTagPicker(ids))
                  })),
            model.tab == .backlog
                ? .init(systemName: "tray.and.arrow.up", label: "Move \(count) tasks to Now", handler: {
                    guard let first else { return }
                    reportAcknowledged(on: first, retry: { model.moveToNow(ids) },
                                       start: { done in model.moveToNowAcknowledged(ids, settled: done) })
                })
                : .init(systemName: "tray.and.arrow.down", label: "Move \(count) tasks to Backlog", handler: {
                    guard let first else { return }
                    reportAcknowledged(on: first, retry: { model.moveToBacklog(ids) },
                                       start: { done in model.moveToBacklogAcknowledged(ids, settled: done) })
                }),
            .init(systemName: "trash", label: "Delete \(count) tasks", handler: { deleteAndMoveFocus(ids) })
        ], summary: selectionSummary(ids), inBar: true, filterTag: selectionFilterTag())
        .accessibilityIdentifier("tasks-selection-bar")
    }

    /// "in #work" after the selection's count: the picked tag in its colour;
    /// several picked read "in #work or #home" in the bar's grey.
    private func selectionFilterTag() -> (title: String, color: Color)? {
        let picks = model.tagPicks(on: model.tab)
        guard let tag = picks.tags.first else { return nil }
        guard picks.count == 1 else { return (picks.phrase, design.tokens.color(.helper)) }
        return (TasksPanelDesign.tagChipTitle(tag),
                TasksPanelDesign.vivid(TasksPanelDesign.tagColours(hue: TasksPanelDesign.oklchHue(for: tagColouring.hue(for: tag)),
                                                                   dark: design.mode == .dark).text, tokens: design.tokens).color)
    }

    /// The selection bar's Date or Tags picker, while open (round 10).
    enum SelectionPicker: Equatable { case date, tags }

    private func selectionPickerBinding(_ picker: SelectionPicker) -> Binding<Bool> {
        Binding(get: { selectionPicker == picker }, set: { open in
            if open { selectionPicker = picker } else if selectionPicker == picker { selectionPicker = nil }
        })
    }

    private func selectionDatePicker(_ ids: [UUID]) -> some View {
        let anchor = ids.first ?? UUID()
        return VStack(alignment: .leading, spacing: 0) {
            TaskDatePickerView(
                choices: model.dateChoices,
                selected: model.commonDueDay(ids),
                onPick: { day in
                    model.setDueDayAcknowledged(day, for: ids) { outcome in
                        if model.pickerResult(outcome, on: anchor, retry: { model.setDueDay(day, for: ids) }) { selectionPicker = nil }
                    }
                },
                onRemove: {
                    model.setDueDayAcknowledged(nil, for: ids) { outcome in
                        if model.pickerResult(outcome, on: anchor, retry: { model.setDueDay(nil, for: ids) }) { selectionPicker = nil }
                    }
                }
            )
            TasksPickerFailureLine(model: model, id: anchor) { selectionPicker = nil }
        }
        .onDisappear { model.clearPickerFailure() }
    }

    private func selectionTagPicker(_ ids: [UUID]) -> some View {
        let anchor = ids.first ?? UUID()
        return VStack(alignment: .leading, spacing: 0) {
            TaskTagPickerView(
                allTags: model.tagChoices(for: ids),
                state: { model.tagState($0, for: ids) },
                onToggle: { tag in
                    model.toggleTagAcknowledged(tag, for: ids) { outcome in
                        _ = model.pickerResult(outcome, on: anchor, retry: { model.toggleTag(tag, for: ids) })
                    }
                },
                onCreate: { tag, completed in
                    model.toggleTagAcknowledged(tag, for: ids) { outcome in
                        if model.pickerResult(outcome, on: anchor, onSaved: completed,
                                              retry: { model.toggleTag(tag, for: ids) }) { completed() }
                    }
                    return false
                },
                focusField: true
            )
            TasksPickerFailureLine(model: model, id: anchor, closeOnRetrySuccess: nil)
        }
        .onDisappear { model.clearPickerFailure() }
    }

    /// What VoiceOver hears after "N selected": what the selected tasks
    /// share, or that they differ ("mixed priority, due Friday, tagged
    /// launch, some tagged home").
    private func selectionSummary(_ ids: [UUID]) -> String {
        let tasks = ids.compactMap { store.listedRecord(withID: $0) }
        guard !tasks.isEmpty else { return "" }
        var parts: [String] = []
        let states = Set(tasks.map(\.status))
        parts.append(states.count == 1 ? (states.first.map { $0.menuTitle } ?? "") : String(localized: "mixed state"))
        let priorities = Set(tasks.map(\.priority))
        if priorities.count > 1 {
            parts.append(String(localized: "mixed priority"))
        } else if let priority = priorities.first, priority != .none {
            parts.append(priority.spokenTitle)
        }
        let days = Set(tasks.map(\.dueDay))
        if days.count > 1 {
            parts.append(String(localized: "mixed dates"))
        } else if let day = days.first ?? nil {
            parts.append(String(localized: "due \(model.dueText(day))"))
        }
        let tags = model.tagChoices(for: ids)
        let all = tags.filter { model.tagState($0, for: ids) == .on }
        let some = tags.filter { model.tagState($0, for: ids) == .mixed }
        if !all.isEmpty { parts.append(String(localized: "tagged \(all.joined(separator: ", "))")) }
        if !some.isEmpty { parts.append(String(localized: "some tagged \(some.joined(separator: ", "))")) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Redraws

/// Whether the page's search showed when the page last drew.
final class TasksDrawnSearch {
    var shown = false
}

/// What a row's cell last reported: its frame in the page and its
/// controls' frames in the row. A Done cell can draw another task after a
/// new query (`TasksDoneSlots`); what it reported then moves to that task.
final class TasksCellReports {
    var frame: CGRect?
    var controls: [CGRect]?
    /// The row's hover, told by the list (`TasksPointer`). Made on first
    /// use: the state's initial value is built on every pass of the cell.
    lazy var hover = AtticRowHover()
}

/// What a row's wrapper shows (slice 1a): a page pass that leaves it the
/// same skips the wrapper, and the wrapper keeps the row and the page copy
/// it was last built with. So the key holds every input the wrapper and its
/// row builders read that no binding, state object or model publication
/// delivers: the whole row (every field of its model, the full due date
/// with its tone and whether it shows, its status, subtasks and due day),
/// the page's state for the row, the design settings and the palette its
/// menus read, and the objects it acts on. A row with an editor, a picker
/// or Done's details open always redraws (they show live state), as
/// `TasksRowKey`.
struct TasksCellKey: Equatable {
    let id: UUID
    let tab: TasksTab
    /// Drawn, or kept built and frozen: a frozen page's rows catch up when
    /// it is drawn again, by this changing.
    let drawn: Bool
    /// What is the same for every row of the page.
    let context: TasksListCellContext
    /// An editor or a picker is open on the row, or Done's details: a pass
    /// always runs it.
    let isLive: Bool
    /// The row's state (a row that left its list and came back has a new one).
    let state: ObjectIdentifier
    /// Whether the cell has drawn the state's latest value: a pass runs a
    /// cell that has not (`TasksRowDrawMark`), and none that has.
    let mark: TasksRowDrawMark

    static func == (lhs: Self, rhs: Self) -> Bool {
        !lhs.isLive && !rhs.isLive && lhs.id == rhs.id && lhs.tab == rhs.tab && lhs.drawn == rhs.drawn
            && lhs.context == rhs.context && lhs.state == rhs.state && lhs.mark.isCurrent && rhs.mark.isCurrent
    }
}

/// What a row's cell is built from that is the same for every row of a
/// page (Option A): a change here runs every drawn row, as it should.
struct TasksListCellContext: Equatable {
    let isActive: Bool
    let opensTaskNotes: Bool
    let cornerSize: CGFloat
    let contentInsets: EdgeInsets
    let chromeInsets: EdgeInsets
    /// The design settings the row's transitions and haptics read.
    let reduceMotion: Bool
    let hapticsEnabled: Bool
    /// The tag colours the row's menus show (the Tags submenu's swatches).
    let palette: AtticTagPalette
    /// The model, the store, the drag session and the pointer.
    let references: [ObjectIdentifier]
}

/// The Now and Later list's body (Option A, reminders-rea.md §6): run only
/// when its key changes. The key holds the list's ids and headers and what
/// is the same for every row, and no field of a task, so an edit, a tick or
/// a selection move runs no row's builder; the row it changed redraws from
/// its own state (`TasksRowState`).
struct TasksListBody<Content: View>: View, Equatable {
    let key: TasksListBodyKey
    @ViewBuilder let content: (TasksListBodyKey) -> Content

    var body: some View {
        let _ = HangDiag.on ? HangDiag.log("list-body tab=\(key.tab) changed: " + HangDiag.diff("list-\(key.tab)", key)) : ()
        content(key)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
}

/// What the list's body draws from, as values (`TasksListBody`).
struct TasksListBodyKey: Equatable {
    struct SearchCount: Equatable {
        let matches: Int
        let total: Int
    }

    let tab: TasksTab
    let drawn: Bool
    let entries: [TasksListSkeletonEntry]
    /// The tab's dropped row states, counted: a row that left and came back
    /// between two frames has the same entry, but its cell must leave the
    /// dropped state for the row's new one (`TasksPageModel.rowStateDrops`).
    let statesDropped: UInt64
    /// Now's rows finished today, while "Completed today" is open.
    let doneIDs: [UUID]
    let doneCount: Int
    let completedTodayExpanded: Bool
    let showsViewLine: Bool
    let view: TasksViewOptions
    let picks: TagPicks
    let filterHidden: Int?
    let turn: TasksFoldTurn?
    let turningPlaces: [UUID: TasksFoldPlace]
    let folded: Set<String>
    let nextEvent: TasksNextEvent?
    let reorderFade: Set<UUID>
    /// Whether Find has a query, and the query itself only while the empty
    /// state draws it: a keystroke that changes what no row shows changes
    /// nothing here.
    let hasQuery: Bool
    let emptyQuery: String
    let openIsEmpty: Bool
    let groupsIsEmpty: Bool
    let searchCount: SearchCount?
    let elsewhere: [TasksElsewhereCount]
    let offersLater: Bool
    let cells: TasksListCellContext
    /// A row has its title editor or a picker open: every page pass runs
    /// the list, and so the live row's cell (`TasksCellKey.isLive`), as on
    /// the trunk; what its editor and pickers read of the page stays current.
    let live: TasksListLiveRow?
}

/// Never equal (`TasksListBodyKey.live`).
struct TasksListLiveRow: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { false }
}

/// Where the page reaches each tab's list target: one `FocusState<Bool>`
/// per tab, held by that tab's `TasksRowFocusOwner` inside the tab's host
/// (host-boundary.md §5). The Tasks list owns the keyboard
/// (list-owned-focus.md §2.1): the target holds it, and the row it acts
/// on is the cursor, `TasksPageModel.keyboardFocus`, so a move from row to
/// row writes no focus state. Set as each owner draws; written only on the
/// tab in use; a change on any tab goes to the page through its owner when
/// `reports` says it stands. The link keeps no closure of the page: it is
/// the page's state (HB-10).
///
/// A tab not in use is never written (§5.1, KB-CLAIM-RACE): SwiftUI applies
/// a focus-state write at a later update and then resigns the window's
/// first responder, whoever holds it, so a write to the tab being left took
/// the keyboard back from the arriving tab's host after its claim. A list
/// target still holding the keyboard on a tab not in use is a failure the
/// tests name (`tabsHoldingFocus(besides:)`), never cleared here.
@MainActor
final class TasksRowFocusLink {
    private var lists: [TasksTab: FocusState<Bool>.Binding] = [:]
    /// Each tab's host, as its owner found it (nil outside a kept host).
    private var hosts: [TasksTab: KeptHostReference] = [:]
    /// The tab in use, the only one the link writes (the page sets this).
    var tabInUse: (() -> TasksTab)?
    /// The cursor (the page sets this; it reads the model only).
    var cursor: (() -> AtticRowFocusID?)?

    func set(_ binding: FocusState<Bool>.Binding, host: KeptHostReference?, for tab: TasksTab) {
        lists[tab] = binding
        hosts[tab] = host
        #if DEBUG
        Self.current = self
        #endif
    }

    #if DEBUG
    /// The link whose owners drew last (tests host one page at a time).
    static weak var current: TasksRowFocusLink?
    #endif

    /// Whether `tab`'s list target holds the keyboard.
    func holds(_ tab: TasksTab) -> Bool {
        lists[tab]?.wrappedValue == true
    }

    /// The tabs other than `tab` whose list target still holds the keyboard.
    func tabsHoldingFocus(besides tab: TasksTab) -> [TasksTab] {
        TasksTab.allCases.filter { $0 != tab && holds($0) }
    }

    /// The row with the keyboard: the cursor. (`tab` is kept for the
    /// callers: one cursor serves every tab, as one focus state did.)
    func value(preferring tab: TasksTab) -> AtticRowFocusID? {
        cursor?()
    }

    /// The one place the page writes a list target. A row of the tab in use
    /// gives that tab's list the keyboard, unless the list itself holds it
    /// already (so a move from row to row writes nothing; a view inside the
    /// list that holds it, a subtask line or a field, gives it up); nil
    /// takes it from the tab in use. A row of another tab is refused. A nil is not written while a
    /// view outside that tab's host holds the keyboard (HB-09,
    /// `KeptContentHostingView.mayLetGo`): the list lost it already, and
    /// its focus state goes false by itself.
    func setValue(_ value: AtticRowFocusID?) {
        guard let tab = tabInUse?(), let binding = lists[tab] else { return }
        if let value, value.page != tab.rawValue { return }
        let holds = value != nil
        guard binding.wrappedValue != holds else { return }
        if !holds, !KeptContentHostingView.mayLetGo(in: hosts[tab]?.host) {
            #if DEBUG
            skippedLetGos += 1
            #endif
            return
        }
        #if DEBUG
        focusWrites += 1
        #endif
        binding.wrappedValue = holds
    }

    /// Whether a press reaches `tab`'s list: the view the window gives the
    /// press to is the tab's host or inside it. A view drawn over the list
    /// in the panel's own host or in an overlay's (a toast, the "+" card,
    /// a dropdown) takes the press for itself. A list outside a kept host
    /// has no such view over it that the page knows of: its presses reach it.
    func reaches(_ event: NSEvent, tab: TasksTab) -> Bool {
        guard let host = hosts[tab]?.host else { return true }
        guard let window = host.window, event.window === window, let top = window.contentView?.superview ?? window.contentView,
              let hit = top.hitTest(top.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow) else { return false }
        return hit === host || hit.isDescendant(of: host)
    }

    #if DEBUG
    /// Nils not written because a view outside the tab's host held the keyboard.
    private(set) var skippedLetGos = 0
    /// Focus state writes the link made (a move from row to row makes none).
    var focusWrites = 0
    #endif

    /// Whether a tab's owner reports the change it saw. A tab letting go
    /// while another tab's list holds the keyboard says nothing: that tab's
    /// own report stands, whichever host updated first.
    func reports(_ holds: Bool, from tab: TasksTab) -> Bool {
        holds || tabsHoldingFocus(besides: tab).isEmpty
    }

    private static var generation: UInt64 = 0
    /// A new number each time a tab's content is built (`TasksPageFocusedContent`).
    static func nextGeneration() -> UInt64 {
        generation &+= 1
        return generation
    }
}

/// Owns one tab's list target: a `FocusState<Bool>` on a clear view behind
/// the tab's content, inside the tab's host. The target is not the
/// content's container: a focus state on a container reads true while any
/// focusable view inside it holds the keyboard (a subtask line, the
/// new-subtask field), so a claim for the list wrote nothing and the keys
/// stayed where they were (PR 71 review F1; tk13-diag.log: `setValue
/// want=true binding-reads=true -> SKIP`). Behind the content it reads true
/// only while the list itself holds the keyboard, and a claim takes the
/// keyboard from a view inside the list as a row's focus did. Its keys
/// still reach the tab's handler, which sits above both.
/// SwiftUI redraws a focus state's owner when the focus system's views
/// change, so the owner is this small view: the content is redrawn only
/// when it was built again or the target gained or lost the keyboard. A
/// change the link says stands goes to the page's handler, held here and
/// not in the link (HB-10).
struct TasksRowFocusOwner<Content: View>: View {
    @FocusState private var listFocused: Bool
    @Environment(\.keptHost) private var host
    let tab: TasksTab
    let link: TasksRowFocusLink
    let changed: (Bool) -> Void
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        let _ = link.set($listFocused, host: host, for: tab)
        onContent
    }

    private var onContent: some View {
        content(listFocused)
            .background {
                Color.clear
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .accessibilityHidden(true)
            }
            .onChange(of: listFocused) { _, holds in
                if link.reports(holds, from: tab) { changed(holds) }
            }
    }
}

/// The Tasks page's content under its focus owner: equal (not redrawn)
/// while the page's body has not run again and the list target's hold is
/// the same. The rows draw the cursor from their row states.
struct TasksPageFocusedContent<Content: View>: View, Equatable {
    let generation: UInt64
    let listFocused: Bool
    @ViewBuilder let content: () -> Content

    var body: some View { content() }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.generation == rhs.generation && lhs.listFocused == rhs.listFocused
    }
}

/// The page redraws from its own observed state (the model, the store); a
/// parent redrawing (a lock, the panel's key state, another page showing)
/// passes the same inputs and does not redraw the list. The chrome's
/// callbacks are the shell's and do not change what the page shows.
///
/// The panel's size is left out (SPEED-TASKSPAGE-BODY-ON-WRITE): the body
/// draws nothing from it. The pager and the top row take their sizes from
/// their own geometry, and event handlers read the page's live size
/// (`pageSize`). A size write that leaves the insets as they were (the
/// corner, the reading column) runs no body here.
extension TasksPage: Equatable {
    nonisolated static func == (lhs: TasksPage, rhs: TasksPage) -> Bool {
        lhs.model === rhs.model && lhs.store === rhs.store
            && lhs.layout.cornerSize == rhs.layout.cornerSize
            && lhs.layout.contentInsets == rhs.layout.contentInsets
            && lhs.layout.chromeInsets == rhs.layout.chromeInsets
            && lhs.addBarFocusSnapshot == rhs.addBarFocusSnapshot
    }
}

// MARK: - Add bar

/// The add bar, observing its own text: a keystroke redraws the bar, never
/// the list above it (spec: one frame per keystroke). Its strip (Date · Tag ·
/// Priority, owner fix 5 A2) shows for a draft and while one of its pickers
/// is open; the suggestions (5 B) float above it while a `#tag` or a date
/// word is being typed.
private struct TasksAddBar: View {
    @ObservedObject var model: TasksPageModel
    @ObservedObject var text: TasksAddBarState
    @Binding var isFocused: Bool
    let editor: AtticTokenFieldEditor
    /// A paste offer owns the area over the bar while it asks.
    let showsStrip: Bool
    /// Files are dragged over it (O17-06): its ring shows where they land.
    var dropTargeted = false
    @Binding var pickerOpen: Bool
    let leave: () -> Bool
    let added: (UUID) -> Void
    let tab: (Bool) -> Bool

    @Environment(\.atticDesign) private var design
    @State private var datePresented = false
    @State private var tagsPresented = false
    @State private var priorityPresented = false
    /// Files dragged over the field itself (its text view takes the drag).
    @State private var fieldDropTargeted = false

    private var hasDraft: Bool { !text.text.text.trimmingCharacters(in: .whitespaces).isEmpty }

    private var suggestion: TaskAddBarText.Suggestion? {
        guard isFocused else { return nil }
        return Self.suggestion(model: model, text: text)
    }

    static func suggestion(model: TasksPageModel, text: TasksAddBarState) -> TaskAddBarText.Suggestion? {
        guard let suggestion = text.text.suggestion(parser: model.parser, caret: text.caret, tags: model.cachedTags),
              suggestion.range != text.hiddenSuggestion else { return nil }
        return suggestion
    }

    /// The suggestion list shows over the focused bar (it takes Tab).
    static func showsSuggestion(model: TasksPageModel, text: TasksAddBarState) -> Bool {
        suggestion(model: model, text: text) != nil
    }

    var body: some View {
        let suggestion = suggestion
        let anyPicker = datePresented || tagsPresented || priorityPresented
        // Files waiting for the new task keep the strip, where they show
        // on its Attach button (O17-06).
        let hasFiles = !text.files.isEmpty || text.stagingFiles > 0
        let stripShown = showsStrip && (hasDraft || anyPicker || hasFiles)
        // What the new task will get, typed or picked (owner item 18): the
        // strip's buttons show it, and its pickers tick it.
        let parts = text.text.parts(parser: model.parser)
        VStack(alignment: .leading, spacing: AtticPickerMetrics.stripToBar) {
                AtticComposerStrip(
                    datePresented: $datePresented,
                    tagsPresented: $tagsPresented,
                    priorityPresented: $priorityPresented,
                    date: parts.dueDay.map { day in
                        let words = model.dueText(day)
                        return AtticStripValue(text: words, spoken: words)
                    },
                    tags: TasksComposerValues.tags(parts.tags),
                    priority: TasksComposerValues.priority(parts.priority),
                    onClearDate: { model.clearComposer(.date, editor: editor); editor.focus() },
                    onClearTags: { model.clearComposer(.tags, editor: editor); editor.focus() },
                    onClearPriority: { model.clearComposer(.priority, editor: editor); editor.focus() },
                    datePicker: {
                        TaskDatePickerView(choices: model.dateChoices, selected: parts.dueDay, onPick: { day in
                            datePresented = false
                            model.pickDate(day, editor: editor)
                        }, onRemove: {
                            datePresented = false
                            model.clearComposer(.date, editor: editor)
                        })
                    },
                    tagPicker: {
                        // Ticks and unticks, and stays open (as a row's).
                        TaskTagPickerView(
                            allTags: model.composerTagChoices,
                            state: { model.composerTagState($0) },
                            onToggle: { model.toggleComposerTag($0, editor: editor) },
                            onCreate: { name, _ in
                                model.toggleComposerTag(name, editor: editor)
                                return true
                            },
                            focusField: true
                        )
                    },
                    priorityPicker: {
                        TaskPriorityPickerView(current: parts.priority, onPick: { priority in
                            priorityPresented = false
                            model.pickPriority(priority, editor: editor)
                        })
                    },
                    files: model.composerFilesValue,
                    onAttach: model.services.chooseComposerFiles == nil ? nil : { model.services.chooseComposerFiles?() },
                    onClearFiles: { model.clearComposerFiles(); editor.focus() },
                    isAccessibilityVisible: stripShown
                )
                // On the bar's edge (U-21): an open or set button's fill
                // stays inside the bar's column (it stood 3.5 pt out when the
                // first icon sat on the plus's line), and the cards it opens
                // start there too.
                .padding(.leading, AtticPickerMetrics.stripLeading)
                // Built with the bar and shown by a frame and an opacity, as
                // the send button is: the first keystroke changes those,
                // never builds the strip (spec: one frame per keystroke).
                .frame(height: stripShown ? AtticPickerMetrics.stripHeight : 0, alignment: .top)
                .opacity(stripShown ? 1 : 0)
                // It rises into place with the bar's spring (round 9).
                .offset(y: stripShown || design.reduceMotion ? 0 : AtticMotionPreset.popover.rise)
                // And pops from the bar's corner in the spring style.
                .scaleEffect(stripShown ? 1 : AtticMotionPreset.popover.hiddenScale(reduceMotion: design.reduceMotion),
                             anchor: .bottomLeading)
                .allowsHitTesting(stripShown)
                .accessibilityHidden(!stripShown)
                .padding(.bottom, stripShown ? 0 : -AtticPickerMetrics.stripToBar)
            AtticAddBar(
                placeholder: model.addPlaceholder,
                text: $text.text.text,
                tokens: AtticAddBar.Tokens(
                    chips: text.text.tokenChips(parser: model.parser, caret: text.caret),
                    isFocused: $isFocused,
                    actions: AtticTokenFieldActions(
                        submit: { command in submit(openingPage: command) },
                        dismissChip: { range in
                            // Turning a chip into text is a step of its own:
                            // ⌘Z makes it a chip again (round 4).
                            text.history.checkpoint(text.text, selection: text.currentSelection)
                            text.text.dismiss(range)
                        },
                        multilinePaste: { pasted in
                            guard let offer = TaskPasteOffer(pasted) else { return false }
                            model.pasteOffer = offer
                            return true
                        },
                        escape: {
                            if model.pasteOffer != nil { model.dismissPasteOffer(); return true }
                            return leave()
                        },
                        edited: { range, replacement in
                            model.noteTextEdit()
                            model.addBarEdited(range, replacement: replacement)
                        },
                        caretMoved: { caret in model.addBarCaretMoved(caret) },
                        suggestionKey: { key in suggestionKey(key) },
                        undoDraft: { model.taskChangeOwnsUndo ? nil : text.undoDraft() },
                        redoDraft: { model.taskChangeOwnsRedo ? nil : text.redoDraft() },
                        selectionMoved: { text.selection = $0 },
                        // Spec § Undo: typing first, then the page (the
                        // task just added, round 5's CI).
                        undoFallback: { model.undo() },
                        redoFallback: { model.redo() },
                        // A pasted file or image waits for the new task
                        // (O17-06).
                        pasteFiles: { providers in
                            model.addComposerFiles(providers)
                            return true
                        },
                        fileDragTargeted: { on in if fieldDropTargeted != on { fieldDropTargeted = on } },
                        tab: tab
                    ),
                    editor: editor
                ),
                onSubmit: { submit(openingPage: false) }
            )
            .atticFocusRing(dropTargeted || fieldDropTargeted, cornerRadius: AtticRadius.control(height: AtticControlSize.addBarHeight))
        }
        .atticDropdown(isPresented: Binding(get: { suggestion != nil }, set: { shown in
            if !shown, let suggestion { text.hiddenSuggestion = suggestion.range }
        }), prefer: .above, label: String(localized: "Suggestions"), takesKeyboard: false, contentHasCard: true,
                         contentHeight: suggestion.map { CGFloat($0.count) * AtticDropdownMetrics.rowHeight + AtticDropdownMetrics.inset * 2 },
                         contentWidth: suggestion.map { AtticSuggestionList.idealWidth(items(for: $0)) }) {
            if let suggestion {
                AtticSuggestionList(items: items(for: suggestion), highlighted: min(text.highlighted, suggestion.count - 1),
                                    onHover: { index in if text.highlighted != index { text.highlighted = index } }) { index in
                    model.accept(suggestion, choice: index, editor: editor)
                    text.highlighted = 0
                }
            }
        }
        .animation(AtticMotionPreset.popover.animation(reduceMotion: design.reduceMotion, showing: stripShown), value: stripShown)
        .onChange(of: stripShown) { _, _ in PerformanceSignposts.watchFrames("StripMotion", seconds: 0.35) }
        .onChange(of: datePresented || tagsPresented || priorityPresented) { _, open in
            pickerOpen = open
            // A closed picker hands the keyboard back to the draft, where
            // its insertion point was (review 14).
            if !open { editor.focus() }
        }
        #if DEBUG
        // Capture seam (`ATTIC_UI_TEST_POPOVER=tag|priority|task-date`,
        // preview identities only): a draft, then the strip's picker opens
        // by itself.
        .onAppear {
            guard let seam = AtticDropdownCaptureSeam.current, seam == .tag || seam == .priority || seam == .taskDate else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                text.text.text = "Pay rent"
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    switch seam {
                    case .tag: tagsPresented = true
                    case .taskDate: datePresented = true
                    default: priorityPresented = true
                    }
                }
            }
        }
        #endif
    }

    private func submit(openingPage: Bool) {
        IdleLatencyTrace.controlDispatched(.addBar)
        if let id = IdleLatencyTrace.span("task_add_submit", {
            model.submitAddBar(openingPage: openingPage)
        }) { added(id) }
    }

    /// The suggestion list's keys (review 15): ↑ ↓ move, Tab or Return take
    /// the highlighted choice and keep editing, Esc hides the list (the
    /// draft stays). With no list, every key goes on as usual.
    private func suggestionKey(_ key: AtticSuggestionKey) -> Bool {
        guard let suggestion else { return false }
        switch key {
        case .up, .down:
            text.highlighted = key == .up ? max(text.highlighted - 1, 0) : min(text.highlighted + 1, suggestion.count - 1)
            // VoiceOver hears the choice the keyboard is on (not the whole
            // list on every keystroke).
            let item = items(for: suggestion)[text.highlighted]
            AccessibilityNotification.Announcement([item.title, item.detail].compactMap { $0 }.joined(separator: ", ")).post()
        case .accept:
            model.accept(suggestion, choice: min(text.highlighted, suggestion.count - 1), editor: editor)
            text.highlighted = 0
        case .dismiss: text.hiddenSuggestion = suggestion.range
        }
        return true
    }

    private func items(for suggestion: TaskAddBarText.Suggestion) -> [AtticSuggestionList.Item] {
        switch suggestion {
        case let .tags(_, _, matches, create):
            return matches.map { AtticSuggestionList.Item(id: $0, title: "#" + $0) }
                + (create.map { [AtticSuggestionList.Item(id: "create-" + $0, title: String(localized: "Create #\($0)"), systemName: "plus")] } ?? [])
        case let .date(_, _, title, day):
            return [AtticSuggestionList.Item(id: day.rawValue, title: title, systemName: "calendar",
                                             detail: model.dateChoices.longDetail(for: day))]
        }
    }
}

/// What the strip's buttons show for the new task (owner item 18).
enum TasksComposerValues {
    /// The Tag button's value: the first tag, and how many more; its
    /// tooltip, all of them.
    static func tags(_ tags: [String]) -> AtticStripValue? {
        guard let first = tags.first else { return nil }
        let more = tags.count - 1
        return AtticStripValue(
            text: more > 0 ? "#\(first) +\(more)" : "#\(first)",
            spoken: more > 0 ? String(localized: "\(first) and \(more) more") : first,
            // The tooltip names every tag (deep review P3-01).
            full: tags.map { "#" + $0 }.joined(separator: " ")
        )
    }

    /// The Priority button's value: its mark, `!!` in High's orange.
    static func priority(_ priority: TaskPriority?) -> AtticStripValue? {
        switch priority {
        case .high?: AtticStripValue(text: "!!", ink: .priorityMark, style: .priorityMark, spoken: String(localized: "High"))
        case .medium?: AtticStripValue(text: "!", ink: .helper, style: .priorityMark, spoken: String(localized: "Medium"))
        case .low?: AtticStripValue(text: "↓", ink: .helper, style: .priorityMark, spoken: String(localized: "Low"))
        case .none?, nil: nil
        }
    }
}

// MARK: - Menu titles

extension TaskStatus {
    var menuTitle: String { String(localized: menuLocalization) }

    var menuLocalization: String.LocalizationValue {
        switch self {
        case .todo: "To Do"
        case .inProgress: "In Progress"
        case .done: "Done"
        case .backlog: "Backlog"
        }
    }
}

extension TaskPriority {
    var menuTitle: String { String(localized: menuLocalization) }

    var menuLocalization: String.LocalizationValue {
        switch self {
        case .none: "No Priority"
        case .low: "Low  ↓"
        case .medium: "Medium  !"
        case .high: "High  !!"
        }
    }
}

// MARK: - Drag to reorder

typealias TasksDragGeometry = AtticReorderGeometry

/// A row being dragged within its group (reorder: it lifts in place, the
/// others slide apart). ⌘B and the menu move a task between Now and Later.
/// The live translation is the cell's own gesture state; the page holds
/// only which row is lifted and where it would land.
struct TasksDrag: Equatable {
    let id: UUID
    let tab: TasksTab
    let group: [UUID]
    let startIndex: Int
    var targetIndex: Int
    /// How far the list has scrolled under the drag (edge auto-scroll):
    /// the row keeps under the pointer and lands by where it is.
    var geometry: TasksDragGeometry?
    var scrolled: CGFloat = 0
    /// Released: the lifted card settles into the gap the neighbours
    /// opened, and the move is committed once it is there.
    var landing = false
}

/// The card a reorder lifts (owner, 2026-10-01: the lifted row was unsteady,
/// sat under other rows and was see-through). It is drawn over the whole
/// page, outside the list, so no row is ever above it and scrolling under
/// it never moves it: it stays under the pointer while the neighbours
/// spring aside. The row's own place in the list keeps the gesture and is
/// invisible meanwhile. Observed only by the card itself, so following the
/// pointer redraws the card and nothing else. Used on the main thread only
/// (it lives on the page's `TasksPointer`).
final class TasksLiftedCard: ObservableObject {
    struct Lift: Equatable {
        let id: UUID
        let tab: TasksTab
        /// The row's frame in the page when it was lifted.
        let origin: CGRect
        /// The card's top in the page.
        var y: CGFloat
        var horizontalTranslation: CGFloat = 0
        /// Shared by the lifted presentation and native drag image.
        var x: CGFloat { origin.minX + horizontalTranslation }
        /// Dropped: the card settles back to its size as it lands.
        var landed = false
    }

    @Published private(set) var lift: Lift?
    /// O14-11: the card as drawn, for the drag out of the panel to carry
    /// (set by the card's layer, which knows how the card is drawn).
    var snapshot: ((Lift, CGFloat) -> TasksDragOut.Card.Images?)?
    /// The card stays drawn in the panel until the system's drag shows the
    /// same picture in its place (`holdForHandOff`, `releaseHandOff`).
    private var heldForHandOff = false
    private var endsAfterHandOff = false

    func begin(id: UUID, tab: TasksTab, origin: CGRect) {
        heldForHandOff = false
        endsAfterHandOff = false
        lift = Lift(id: id, tab: tab, origin: origin, y: origin.minY)
    }

    /// The drag out of the panel takes over: the card stays until the
    /// system's drag image is on screen over it, so nothing flashes.
    func holdForHandOff() {
        guard lift != nil else { return }
        heldForHandOff = true
    }

    func releaseHandOff() {
        guard heldForHandOff else { return }
        heldForHandOff = false
        if endsAfterHandOff {
            endsAfterHandOff = false
            lift = nil
        }
    }

    /// Keep the original grip in both axes. Only this card observes the
    /// movement; the list's reorder targets still use vertical translation.
    func follow(_ translation: CGFloat, horizontal: CGFloat = 0) {
        guard var lift else { return }
        let y = lift.origin.minY + translation
        guard y != lift.y || horizontal != lift.horizontalTranslation else { return }
        lift.y = y
        lift.horizontalTranslation = horizontal
        self.lift = lift
    }

    /// The card settles at `y` (the caller animates it).
    func land(at y: CGFloat) {
        guard var lift else { return }
        lift.y = y
        lift.horizontalTranslation = 0
        lift.landed = true
        self.lift = lift
    }

    func end() {
        if heldForHandOff {
            endsAfterHandOff = true
            return
        }
        if lift != nil { lift = nil }
    }

    /// Where the card lands: the top of the gap the neighbours opened at
    /// `drag.targetIndex` (the rows between moved by the lifted row's
    /// height), less what the list scrolled under the drag.
    nonisolated static func landing(of drag: TasksDrag, originY: CGFloat, heights: (UUID) -> CGFloat) -> CGFloat {
        if let geometry = drag.geometry {
            return originY - drag.scrolled + geometry.landingDelta(start: drag.startIndex, target: drag.targetIndex)
        }
        var y = originY - drag.scrolled
        if drag.targetIndex > drag.startIndex {
            for index in (drag.startIndex + 1)...drag.targetIndex where drag.group.indices.contains(index) {
                y += heights(drag.group[index])
            }
        } else if drag.targetIndex < drag.startIndex {
            for index in drag.targetIndex..<drag.startIndex where drag.group.indices.contains(index) {
                y -= heights(drag.group[index])
            }
        }
        return y
    }
}

/// Draws the lifted card where the pointer holds it.
struct TasksLiftedCardLayer<Card: View>: View {
    @ObservedObject var lift: TasksLiftedCard
    @ViewBuilder let card: (TasksLiftedCard.Lift) -> Card
    @Environment(\.self) private var environment
    @Environment(\.atticDesign) private var design
    /// Picked up (Accepted 2026-11-10): the card grows to
    /// `AtticMotionScale.liftScale` on `lift`, and back as it lands.
    @State private var raised = false

    var body: some View {
        // The drag out of the panel carries this card as drawn here.
        let _ = installSnapshot()
        ZStack(alignment: .topLeading) {
            if let current = lift.lift {
                card(current)
                    .frame(width: current.origin.width, alignment: .topLeading)
                    .modifier(AtticReorderLiftModifier(lifted: true))
                    .scaleEffect(Self.scale(raised: raised, landed: false, reduceMotion: design.reduceMotion))
                    .offset(x: current.x, y: current.y)
            }
        }
        .onChange(of: lift.lift?.id, initial: true) { _, id in
            raised = false
            guard id != nil, !design.reduceMotion else { return }
            withAnimation(Self.liftAnimation) { raised = true }
        }
        // Landing: back to its size in a transaction of its own, so the
        // drop's commit (the landing's completion) never waits for it.
        .onChange(of: lift.lift?.landed == true) { _, landed in
            guard landed, raised else { return }
            withAnimation(Self.settleAnimation) { raised = false }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { installSnapshot() }
        .onDisappear { lift.snapshot = nil }
    }

    /// Settling back on the drop: the press spring (0.20 s, no bounce).
    static var settleAnimation: Animation {
        .spring(duration: AtticMotionScale.press.response, bounce: 0)
    }

    static var liftAnimation: Animation {
        .spring(duration: AtticMotionScale.lift.response, bounce: AtticMotionScale.lift.bounce)
    }

    /// The card's scale: lifted while held, back to 1 as it lands; never
    /// when motion is reduced.
    static func scale(raised: Bool, landed: Bool, reduceMotion: Bool) -> CGFloat {
        raised && !landed && !reduceMotion ? AtticMotionScale.liftScale : 1
    }

    private func installSnapshot() {
        lift.snapshot = { [environment, card] current, scale in
            TasksDragOut.Card.Images(card: card(current), width: current.origin.width, environment: environment, scale: scale)
        }
    }
}

typealias TasksDragCancellation = AtticDragCancellation

/// One drag's live state outside view state (round 4, Astra's final 7):
/// whether it was cancelled (Esc while tracking, a hide, a page change),
/// where the pointer is, the last translation, the rows' control frames
/// (a press on them never starts a drag), and the edge auto-scroll's timer.
@MainActor
final class TasksDragSession {
    /// Set when the drag is cancelled: nothing about this press moves or
    /// commits until the button comes up (`end`).
    private(set) var isCancelled = false
    let cancellation = TasksDragCancellation()
    var translation: CGFloat = 0
    var horizontalTranslation: CGFloat = 0
    var location: CGPoint?
    var controlFrames: [TasksRowID: [CGRect]] = [:]
    /// Which cell reported each row's control frames (`TasksCellReports`).
    private var controlOwners: [TasksRowID: ObjectIdentifier] = [:]
    var timer: Timer?
    var geometry: TasksDragGeometry?
    var geometryTab: TasksTab?
    weak var cachedScrollView: NSScrollView?

    private(set) var scrollViewVisitCount = 0
    func scrollView(at point: CGPoint, in page: NSView) -> NSScrollView? {
        guard let window = page.window else { return nil }
        let windowPoint = page.convert(point, to: nil)
        if let scroll = cachedScrollView, scroll.window === window,
           !scroll.isHiddenOrHasHiddenAncestor,
           scroll.convert(scroll.bounds, to: nil).contains(windowPoint),
           (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height { return scroll }
        var found: NSScrollView?
        func visit(_ view: NSView) {
            scrollViewVisitCount += 1
            if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
               scroll.convert(scroll.bounds, to: nil).contains(windowPoint),
               (scroll.documentView?.frame.height ?? 0) > scroll.contentView.bounds.height {
                found = scroll
            }
            view.subviews.forEach(visit)
        }
        if let content = window.contentView { visit(content) }
        cachedScrollView = found
        return found
    }

    /// A row's controls, as its cell reports them.
    func setControlFrames(_ frames: [CGRect], for row: TasksRowID, from cell: TasksCellReports) {
        controlFrames[row] = frames
        controlOwners[row] = ObjectIdentifier(cell)
    }

    /// A departing cell retires only the controls it last reported.
    func removeControlFrames(for row: TasksRowID, of cell: TasksCellReports) {
        guard controlOwners[row] == ObjectIdentifier(cell) else { return }
        controlFrames[row] = nil
        controlOwners[row] = nil
    }

    /// A cell now draws another task (a Done row after a new query,
    /// `TasksDoneSlots`): its controls move to that task, and the task it
    /// drew keeps none of them unless another cell reported them since.
    func moveControlFrames(from old: TasksRowID, to new: TasksRowID, of cell: TasksCellReports) {
        removeControlFrames(for: old, of: cell)
        guard let frames = cell.controls else { return }
        setControlFrames(frames, for: new, from: cell)
    }

    func cancel() { isCancelled = true }

    /// This press's decision, taken once when it starts (round 5, F4): a
    /// press on a row's title stays a drag however far the row then moves
    /// or the list scrolls under it, and a press on a control never
    /// becomes one.
    private var press: (id: UUID, start: CGPoint, allowed: Bool)?

    /// Whether the press that started at `start` on row `id` may drag.
    /// `decide` runs once per press, when the row is where it was pressed;
    /// every later update and the release reuse its answer.
    func allows(_ id: UUID, start: CGPoint, decide: (CGPoint) -> Bool) -> Bool {
        if let press, press.id == id, press.start == start { return press.allowed }
        let allowed = decide(start)
        press = (id, start, allowed)
        return allowed
    }

    /// A mouse button went down: whatever the last press decided is
    /// forgotten. A press that never dragged (on a control, or a click)
    /// ends no gesture, so without this its answer could be reused by a
    /// later press at the same point once the row had moved.
    func newPress() {
        press = nil
    }

    /// The press is over (released or cancelled by the system).
    func end() {
        cancellation.end()
        press = nil
        isCancelled = false
        timer?.invalidate()
        timer = nil
        location = nil
        translation = 0
        horizontalTranslation = 0
        geometry = nil
        geometryTab = nil
        cachedScrollView = nil
    }

    /// A press at `point` (page space) on row `id`, whose frame in the page
    /// starts at `origin`, landed on one of its controls.
    func isOnControl(_ id: TasksRowID, at point: CGPoint, rowOrigin origin: CGPoint?) -> Bool {
        guard let origin, let frames = controlFrames[id] else { return false }
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        return frames.contains { $0.insetBy(dx: -2, dy: -2).contains(local) }
    }

    /// The edge auto-scroll's step for a pointer at `y`: 0 inside the
    /// usable viewport, up to `maximum` points a tick within `zone` of its
    /// top (negative) or bottom (positive) edge, growing with depth.
    nonisolated static func autoScrollStep(y: CGFloat, top: CGFloat, bottom: CGFloat, zone: CGFloat = 40, maximum: CGFloat = 14) -> CGFloat {
        guard bottom > top else { return 0 }
        if y < top + zone { return -maximum * min(1, max(0, (top + zone - y) / zone)) }
        if y > bottom - zone { return maximum * min(1, max(0, (y - (bottom - zone)) / zone)) }
        return 0
    }
}

#if DEBUG
/// DEBUG count of the row wrapper's bodies per row, beside
/// `AtticTaskRow.evaluations` for the row leaf, and the drag group each
/// wrapper would start a drag with (design/tasks-breadth.md, slice 1a).
/// A generic view cannot keep its own static state.
@MainActor enum TasksCellBodyCounts {
    /// Off unless a test turns it on (and clears it after): the
    /// dictionaries keep row payloads and palettes (Astra R-10).
    static var records = false
    static var evaluations: [TasksRowID: Int] = [:]
    /// Off unless a test reads them: the closures hold the page.
    static var recordsDragGroups = false
    static var dragGroups: [TasksRowID: () -> [UUID]] = [:]

    /// The page copy's palette each time a wrapper's row builder runs (the
    /// palette its menus read), and each leaf build with what it drew.
    static var builderPalettes: [TasksRowID: AtticTagPalette] = [:]
    /// The palette each pass that builds a row's wrapper reads.
    static var passPalettes: [TasksRowID: AtticTagPalette] = [:]
    static var leaves: [TasksRowID: Int] = [:]
    static var leafModels: [TasksRowID: AtticTaskRowModel] = [:]
    /// The VoiceOver action names each row's leaf last built (what
    /// `atticTaskAccessibilityActions` hands the row).
    static var leafActionNames: [TasksRowID: [String]] = [:]
    /// What each row's leaf last drew of the page's state for it: the
    /// selection tint (and its actions button) and the keyboard's ring.
    static var leafStates: [TasksRowID: (isSelected: Bool, isFocused: Bool)] = [:]
    /// The row state each wrapper last drew from (slice 1b).
    static var cellStates: [TasksRowID: TasksRowStateValue] = [:]

    /// Each wrapper run in order, and whether its page was drawn.
    static var drawnRuns: [(row: TasksRowID, drawn: Bool)] = []

    static func noteCellState(_ row: TasksRowID, _ value: TasksRowStateValue, drawn: Bool) {
        guard records else { return }
        cellStates[row] = value
        drawnRuns.append((row, drawn))
    }
    /// How many times a row's drag group was worked out.
    static var groupLookups = 0

    /// How many times a page pass ran each row's builder (`cell()`): a lazy
    /// list's `ForEach` runs it for the rows it builds, not for every entry
    /// (scale-work audit #1).
    static var passes: [TasksRowID: Int] = [:]

    static func notePass(_ row: TasksRowID, palette: AtticTagPalette) {
        guard records else { return }
        passPalettes[row] = palette
        passes[row, default: 0] += 1
    }

    static func noteBuilder(_ row: TasksRowID, palette: AtticTagPalette) {
        if records { builderPalettes[row] = palette }
    }

    static func noteLeaf(_ row: TasksRowID, model: AtticTaskRowModel, isSelected: Bool = false, isFocused: Bool = false) {
        guard records else { return }
        leaves[row, default: 0] += 1
        leafModels[row] = model
        leafStates[row] = (isSelected, isFocused)
    }

    static func noteLeafActions(_ row: TasksRowID, _ names: @autoclosure () -> [String]) {
        guard records else { return }
        leafActionNames[row] = names()
    }

    static func note(_ row: TasksRowID, dragGroup: @escaping () -> [UUID]) {
        guard records else { return }
        evaluations[row, default: 0] += 1
        if recordsDragGroups { dragGroups[row] = dragGroup }
    }

    static func noteGroupLookup() {
        if records { groupLookups += 1 }
    }

    /// Empties every record (a test's setUp and tearDown).
    static func reset() {
        evaluations = [:]
        dragGroups = [:]
        builderPalettes = [:]
        passPalettes = [:]
        passes = [:]
        leaves = [:]
        leafModels = [:]
        leafActionNames = [:]
        leafStates = [:]
        cellStates = [:]
        drawnRuns = []
        groupLookups = 0
    }
}
#endif

extension View {
    /// DEBUG: the row a cell's context-menu body runs are counted under.
    @ViewBuilder
    func tasksCountTag(_ row: TasksRowID) -> some View {
        #if DEBUG
        environment(\.atticContextMenuCountTag, AnyHashable(row))
        #else
        self
        #endif
    }
}

/// The release's check that the group lifted is still whole (Astra R-2):
/// one set of the group shown, so the work grows with the group, not its
/// square (Astra R-9).
enum TasksDragRelease {
    static func hasLeft<ID: Hashable>(_ lifted: [ID], from group: [ID]) -> Bool {
        let shown = Set(group)
        return lifted.contains { !shown.contains($0) }
    }
}

/// A row that can be dragged to reorder (owner fix 6, review 1). The lift is
/// a modifier (the row keeps its identity mid-drag); the translation lives in
/// `@GestureState`, which resets itself when the system cancels the drag, and
/// that reset clears the lift, so nothing stays lifted. The drag starts on
/// the row itself (not its circle, its quick look or a text field), at
/// once, without a hold, key or not.
struct TasksReorderCell<Row: View, Below: View>: View, Equatable {
    /// What the row shows (slice 1a): a page pass with the same key skips
    /// this wrapper.
    let key: TasksCellKey
    /// The cell redraws itself when the selection, editing or keyboard
    /// focus move (the focus ring lagging a row behind, the computer-use
    /// review's bug 4): it observes its row's own state while its page is
    /// drawn (slice 1b: not every change to the model), and nothing while
    /// its page is kept built but not drawn (round 11).
    let model: TasksPageModel
    let state: TasksRowState
    let id: UUID
    let tab: TasksTab
    /// The rows a drag moves among, read when the drag starts.
    let group: () -> [UUID]
    @Binding var drag: TasksDrag?
    /// Page state the row shows (its open picker, a file over it), read in
    /// this cell's own body so the row redraws when they change: a lazy
    /// list's cells are not rebuilt when only the page's state changes.
    @Binding var metaPopover: TasksMetaPopover?
    @Binding var fileDropRow: TasksRowID?
    /// The row whose card is out of the panel (O17-12): it stays hidden.
    @Binding var dragOutRow: TasksRowID?
    /// The drag's live state: cancellation, pointer, control frames.
    let session: TasksDragSession
    /// Where the rows are in the page (each cell reports its own).
    let pointer: TasksPointer
    /// Whether a press at this page point may start a drag (not on the
    /// row's circle, checklist, date or tags).
    let allowsStart: (CGPoint) -> Bool
    let heights: (UUID) -> CGFloat
    let onBegin: () -> Void
    /// The pointer moved the lifted row this far (the lifted card follows).
    let onMove: (CGFloat) -> Void
    let onEnd: (TasksDrag) -> Void
    let onPushPastGroup: () -> Void
    /// The pointer is at this page point: whether it is in another day
    /// that takes the row (Adaptive picks), where the drop line then shows
    /// and the row's own day gives back its place.
    let crossDay: (CGPoint) -> Bool
    @ViewBuilder let row: (TasksCellLive) -> Row
    @ViewBuilder let below: (TasksCellLive) -> Below

    @Environment(\.atticDesign) private var design
    @GestureState private var translation: CGFloat?
    @State private var pushedPast = false
    /// What this cell last reported of its row (its frame, its controls).
    @State private var reports = TasksCellReports()

    var body: some View {
        #if DEBUG
        let _ = TasksCellBodyCounts.note(TasksRowID(tab: tab, id: id), dragGroup: group)
        #endif
        let lifted = drag?.id == id && translation != nil
        let hidden = lifted || (drag?.id == id && drag?.landing == true) || dragOutRow == TasksRowID(tab: tab, id: id)
        // Read here, in the cell's own body, so a new target moves the
        // neighbours at once (a list's lazy cells do not re-read the page).
        let offset = drag.map { Self.offset(of: id, in: $0, heights: heights) } ?? 0
        // Drawn is not active: a page kept built beside the one shown draws
        // its rows, but the keyboard, the editors and the pickers belong to
        // the copy on the page the person is on (round 12).
        let active = model.tab == tab && model.isPageShown
        let focusID = AtticRowFocusID(page: tab.rawValue, id: id)
        // Observed only while drawn: a page kept built reads the untracked
        // mirror, and catches up when `key.drawn` turns true.
        let value = state.read(drawn: key.drawn)
        // The cell has drawn its state's latest value (`TasksRowDrawMark`).
        let _ = state.drawMark.markDrawn()
        #if DEBUG
        let _ = model.noteRowStateMount(reports, row: TasksRowID(tab: tab, id: id), state: state, drawn: key.drawn)
        let _ = model.noteRowStateRead(tab: tab, drawn: key.drawn)
        let _ = TasksCellBodyCounts.noteCellState(TasksRowID(tab: tab, id: id), value, drawn: key.drawn)
        #endif
        let live = TasksCellLive(
            state: value,
            metaPopover: active && metaPopover?.id == id && metaPopover?.tab == tab ? metaPopover : nil,
            // Whether it has the keyboard: the model's copy of the page's
            // focus (`TasksPageModel.keyboardFocus`), through the row state.
            // The list holds the keyboard (list-owned-focus.md §2.1): the
            // row takes no focus and answers no key itself (`pageKey`).
            focus: AtticRowFocus(listOwned: focusID, isFocused: active && value.isFocused),
            isDropTarget: active && fileDropRow == TasksRowID(tab: tab, id: id),
            isActive: active
        )
        VStack(alignment: .leading, spacing: 0) {
            // An ordinary gesture on the row: its buttons (the circle, the
            // date, the tags, the checklist) keep their clicks; a press that
            // moves 4 pt drags at once, with no hold.
            row(live)
                .tasksCountTag(TasksRowID(tab: tab, id: id))
                .onAtticRowControlFramesChange { [session, id, tab, reports] frames in
                    MainActor.assumeIsolated {
                        reports.controls = frames
                        session.setControlFrames(frames, for: TasksRowID(tab: tab, id: id), from: reports)
                    }
                }
                // Not while its title editor is open (read from its state).
                .simultaneousGesture(gesture, including: value.isEditingTitle ? .subviews : .all)
            below(live)
        }
        // The list tells the row when the pointer is in it (`AtticRowHover`):
        // the row's hovered parts hold no hover region of their own.
        .environment(\.atticRowHover, reports.hover)
        // Lifted, the row is the card over the page (`TasksLiftedCard`):
        // its place here keeps the gesture alive and shows nothing, until
        // the card has landed in the gap.
        .opacity(hidden ? 0.001 : 1)
        .offset(y: hidden ? 0 : offset)
        .animation(hidden || design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.settle.animation(reduceMotion: false), value: offset)
        // A Done row's cell can draw another task after a new query
        // (`TasksDoneSlots`): its controls' frames go with it.
        .onChange(of: id) { [session, pointer, tab, reports] old, new in
            session.moveControlFrames(from: TasksRowID(tab: tab, id: old), to: TasksRowID(tab: tab, id: new), of: reports)
            pointer.moveFrame(from: TasksRowID(tab: tab, id: old), to: TasksRowID(tab: tab, id: new), of: reports)
        }
        // Each row's frame in the page, for the pointer's questions (which
        // row a right-click, a drop or a drag-out is on) and the reveal.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: TasksPage.slotSpace(tab)) } action: { [pointer, tab, id, reports] frame in
            reports.frame = frame
            pointer.setFrame(frame, for: TasksRowID(tab: tab, id: id), from: reports)
        }
        // A lazy cell can reappear at the same geometry. Its disappearance
        // removed these registrations, so geometry-change callbacks alone
        // cannot restore the live row and control hit regions.
        .onAppear { [session, pointer, tab, id, reports] in
            let row = TasksRowID(tab: tab, id: id)
            if let frame = reports.frame { pointer.setFrame(frame, for: row, from: reports) }
            if let controls = reports.controls { session.setControlFrames(controls, for: row, from: reports) }
        }
        .onDisappear { [session, pointer, tab, id, reports, model] in
            let row = TasksRowID(tab: tab, id: id)
            session.removeControlFrames(for: row, of: reports)
            pointer.removeFrame(for: row, of: reports)
            #if DEBUG
            model.noteRowStateUnmount(reports)
            #endif
        }
        .onChange(of: translation == nil) { _, ended in
            guard ended else { return }
            // Released, cancelled by the system or by Esc: the lift goes
            // (a release is landing, committed by `onEnded`), and the next
            // press starts afresh.
            pushedPast = false
            if drag?.id == id, drag?.landing != true { drag = nil }
            session.end()
        }
        #if DEBUG
        .environment(\.atticFocusCensusScope, "list")
        #endif
    }

    private var gesture: some Gesture {
        // Measured in the tab's own space, which reaches inside its host;
        // the page's space is declared outside it (host-boundary.md §5).
        // A point goes to the page's space with the pager's offset, as the
        // row frames do (`TasksPointer.pageOffset`).
        let toPage = { [pointer, tab] (point: CGPoint) in CGPoint(x: point.x + pointer.pageOffset(tab), y: point.y) }
        return DragGesture(minimumDistance: 4, coordinateSpace: TasksPage.slotSpace(tab))
            .updating($translation) { value, state, _ in
                guard session.allows(id, start: toPage(value.startLocation), decide: allowsStart) else { return }
                state = value.translation.height
            }
            .onChanged { value in
                // The press decision first: a refused press never works out
                // a group. Then the group once, when the drag lifts.
                guard !session.isCancelled, session.allows(id, start: toPage(value.startLocation), decide: allowsStart) else { return }
                let group = drag?.id == id ? drag?.group ?? [] : self.group()
                guard let start = session.geometry?.index(id) ?? group.firstIndex(of: id) else { return }
                session.translation = value.translation.height
                session.horizontalTranslation = value.translation.width
                session.location = toPage(value.location)
                onMove(value.translation.height)
                let scrolled = drag?.id == id ? (drag?.scrolled ?? 0) : 0
                let moved = value.translation.height + scrolled
                if drag?.id != id {
                    drag = TasksDrag(id: id, tab: tab, group: group, startIndex: start, targetIndex: start)
                    onBegin()
                    drag?.geometry = session.geometry
                    onMove(value.translation.height)
                }
                // In another day, the drop line shows there and this day's
                // rows go back to their places.
                let crossing = crossDay(toPage(value.location))
                let target = crossing ? start
                    : Self.target(start: start, translation: moved, group: group, heights: heights, geometry: session.geometry)
                if drag?.targetIndex != target { drag?.targetIndex = target }
                // Pushing past the group's end: say why it stops there.
                let past = !crossing
                    && Self.pushesPastGroup(start: start, translation: moved, group: group, heights: heights, geometry: session.geometry)
                if past, !pushedPast { onPushPastGroup() }
                if past != pushedPast { pushedPast = past }
            }
            .onEnded { value in
                // A queued Escape must be read before the release commits.
                session.cancellation.poll()
                // A cancelled press never commits on release.
                guard !session.isCancelled, session.allows(id, start: toPage(value.startLocation), decide: allowsStart) else { return }
                // The release lands among the group as it is now, as on the
                // trunk; a row that has left it since the lift means the
                // drop lands back and writes nothing (Astra R-2).
                let group = self.group()
                let lifted = drag?.id == id ? drag?.group ?? group : group
                let left = TasksDragRelease.hasLeft(lifted, from: group)
                guard let start = session.geometry?.index(id) ?? group.firstIndex(of: id) else { return }
                let moved = value.translation.height + (drag?.id == id ? (drag?.scrolled ?? 0) : 0)
                let crossing = crossDay(toPage(value.location))
                let target = crossing || left ? start
                    : Self.target(start: start, translation: moved, group: group, heights: heights, geometry: session.geometry)
                onEnd(TasksDrag(id: id, tab: tab, group: group, startIndex: start, targetIndex: target, geometry: session.geometry))
            }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }

    static func offset(of id: UUID, in drag: TasksDrag, heights: (UUID) -> CGFloat) -> CGFloat {
        AtticReorderSupport.offset(of: id, in: AtticReorderPosition(
            id: drag.id, group: drag.group, startIndex: drag.startIndex, targetIndex: drag.targetIndex,
            geometry: drag.geometry), heights: heights)
    }

    static func target(start: Int, translation: CGFloat, group: [UUID], heights: (UUID) -> CGFloat,
                       geometry: TasksDragGeometry? = nil) -> Int {
        AtticReorderSupport.target(start: start, translation: translation, group: group,
                                   heights: heights, geometry: geometry)
    }

    static func pushesPastGroup(start: Int, translation: CGFloat, group: [UUID],
                                heights: (UUID) -> CGFloat, geometry: TasksDragGeometry? = nil) -> Bool {
        AtticReorderSupport.pushesPastGroup(start: start, translation: translation,
                                            group: group, heights: heights, geometry: geometry)
    }
}

/// "Not saved · Retry" inside an open picker, for its row's change.
private struct TasksPickerFailureLine: View {
    @ObservedObject var model: TasksPageModel
    let id: UUID
    /// Called when a retry saved (a date pop-over then closes).
    var closeOnRetrySuccess: (() -> Void)?

    var body: some View {
        if let failure = model.pickerFailure, failure.id == id {
            AtticErrorLine(message: failure.canRetry ? String(localized: "Not saved") : failure.message,
                           actionTitle: failure.canRetry ? String(localized: "Retry") : String(localized: "OK"),
                           onRetry: {
                               if failure.canRetry {
                                   if model.retryPickerChange() { closeOnRetrySuccess?() }
                               } else {
                                   model.clearPickerFailure()
                               }
                           })
                .padding(.horizontal, AtticPopoverMetrics.rowPadding)
                .accessibilityIdentifier("tasks-picker-failure")
        }
    }
}

/// What a row shows from the page's state, read by its cell as it draws
/// (the page's state read from a closure the lazy list kept is stale).
struct TasksCellLive {
    /// The row and the page's state for it (`TasksRowState`), as the cell
    /// read it.
    let state: TasksRowStateValue
    let metaPopover: TasksMetaPopover?
    let focus: AtticRowFocus
    let isDropTarget: Bool
    /// The row's page is the one shown, on the tab the person is on: it
    /// alone opens editors and pickers and takes the keyboard (round 12).
    let isActive: Bool
}

/// A quiet line over the add bar while a drag or ⌘↑ ⌘↓ meets the edge of
/// its group (review 10).
private struct TasksBoundaryHint: View {
    let text: String

    var body: some View {
        HStack(spacing: AtticSpacing.s4) {
            AtticIcon(systemName: "arrow.up.and.down", size: AtticTaskRowMetrics.detailsIconSize, weight: .medium, ink: .icon)
            AtticText(verbatim: text, style: .controlLabel, ink: .helper)
        }
        .frame(height: AtticErrorLineMetrics.height)
        .padding(.leading, TasksDesignMetrics.textX - AtticSpacing.panelMargin - AtticTaskRowMetrics.detailsIconSize - AtticSpacing.s4)
        .accessibilityElement(children: .combine)
    }
}

/// Removing an AppKit observer does not release a copy SwiftUI saved in
/// `@State`. Clear the handlers directly, and let observer blocks hold only
/// this owner weakly, so neither saved tokens nor page captures form a cycle.
@MainActor
private final class TasksPageEventMonitors {
    private var tokens: [Any] = []
    private var handlers: [(NSEvent) -> NSEvent?] = []
    var isInstalled: Bool { !tokens.isEmpty }

    func add(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) {
        let index = handlers.count
        handlers.append(handler)
        if let token = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            guard let self, self.handlers.indices.contains(index) else { return event }
            return self.handlers[index](event)
        }) {
            tokens.append(token)
        }
    }

    func stop() {
        for token in tokens { NSEvent.removeMonitor(token) }
        tokens.removeAll()
        handlers.removeAll()
    }
}

/// The rows' frames in the page and the current menu invocation, kept out
/// of view state (writing them redraws nothing).
final class TasksPointer {
    /// The pager's live placement, read only when an interaction asks about
    /// a frame. The geometry observers remain steady while a page follows
    /// the fingers. Defaults to zero for standalone pointer tests.
    var pageOffset: (TasksTab) -> CGFloat = { _ in 0 }
    private var localFrames: [TasksRowID: CGRect] = [:]
    /// Page-space frames, by (tab, task). A task shown on Now and Done still
    /// has two independent frames (round 12).
    var frames: [TasksRowID: CGRect] {
        get {
            Dictionary(uniqueKeysWithValues: localFrames.map { row, frame in
                (row, frame.offsetBy(dx: pageOffset(row.tab), dy: 0))
            })
        }
        set {
            localFrames = Dictionary(uniqueKeysWithValues: newValue.map { row, frame in
                (row, frame.offsetBy(dx: -pageOffset(row.tab), dy: 0))
            })
        }
    }
    func frame(for row: TasksRowID) -> CGRect? {
        localFrames[row]?.offsetBy(dx: pageOffset(row.tab), dy: 0)
    }
    /// A file hover only needs registered cells on this tab. Keep their
    /// local frames and offset the one under the pointer, rather than
    /// copying and offsetting the entire frame dictionary on every drag tick.
    func fileDropRow(at point: CGPoint, in tab: TasksTab, eligible ids: Set<UUID>) -> UUID? {
        let dx = pageOffset(tab)
        return localFrames.first {
            $0.key.tab == tab && ids.contains($0.key.id) &&
            $0.value.offsetBy(dx: dx, dy: 0).contains(point)
        }?.key.id
    }
    /// This SwiftUI button lives between rows and must keep its native click.
    private var localCompletedTodayFrames: [TasksTab: CGRect] = [:]
    var completedTodayFrames: [TasksTab: CGRect] {
        get {
            Dictionary(uniqueKeysWithValues: localCompletedTodayFrames.map { tab, frame in
                (tab, frame.offsetBy(dx: pageOffset(tab), dy: 0))
            })
        }
        set {
            localCompletedTodayFrames = Dictionary(uniqueKeysWithValues: newValue.map { tab, frame in
                (tab, frame.offsetBy(dx: -pageOffset(tab), dy: 0))
            })
        }
    }
    func setCompletedTodayFrame(_ frame: CGRect?, for tab: TasksTab) {
        localCompletedTodayFrames[tab] = frame
    }
    /// Now's day headers' frames in the page, by group key (a row dragged
    /// into another day finds the day under the pointer).
    private var localHeaderFrames: [String: CGRect] = [:]
    var headerFrames: [String: CGRect] {
        get { localHeaderFrames.mapValues { $0.offsetBy(dx: pageOffset(.now), dy: 0) } }
        set { localHeaderFrames = newValue.mapValues { $0.offsetBy(dx: -pageOffset(.now), dy: 0) } }
    }
    func setHeaderFrame(_ frame: CGRect?, for key: String) {
        localHeaderFrames[key] = frame
    }
    func headerFrame(for key: String) -> CGRect? {
        localHeaderFrames[key]?.offsetBy(dx: pageOffset(.now), dy: 0)
    }
    /// Where a row dragged out of its day would land (Adaptive picks).
    let dayDrop = TasksDayDropState()
    /// The card a reorder lifts, over the whole page.
    let liftedCard = TasksLiftedCard()
    /// Tests: receives a drag out of the panel instead of AppKit.
    var startDragOut: ((TasksTextExport, CGPoint) -> Void)?
    /// Tests: receives ⌥⌘V's anchor instead of the native menu.
    var openViewOptions: ((NSView) -> Void)?
    /// The page's own view: a press is placed in the page from its event.
    weak var view: NSView?
    /// O17-13: where a file dropped at a page point settles (the page
    /// sets it; `AtticDropLanding` asks through it).
    var dropLandingSlot: ((CGPoint) -> CGRect?)?
    /// The row that has the keyboard (the page's focus), for tests: which
    /// row a Tab reached (deep review P2-04).
    var keyboardRow: TasksRowID?
    #if DEBUG
    /// Tests: the rows whose cells last drew them as the keyboard's row (with
    /// its ring), so a test can tell a focus the row never drew (P2-04).
    private(set) var drawnFocus: Set<TasksRowID> = []
    /// The focus reported by a live inline control, after a real key event.
    var keyboardControl: (() -> AnyHashable?)?
    /// Tests can reproduce a late focus report after a control disappears.
    weak var keyboardControlRequests: AtticFocusRequests?

    func noteDrawnFocus(_ row: TasksRowID, _ focused: Bool) {
        if focused { drawnFocus.insert(row) } else { drawnFocus.remove(row) }
    }
    #endif

    /// One context menu's binding: the row it was opened on and what its
    /// commands act on, taken at the press that opened it.
    struct Invocation: Equatable {
        let row: TasksRowID
        let targets: [UUID]
        /// The opening press's timestamp: the menu that begins with this
        /// event is the one it binds.
        var pressedAt: TimeInterval = 0
    }

    private(set) var invocation: Invocation?

    /// The binding for a menu on `row`: only one opened by a press on that
    /// same row (a menu on another row never inherits it).
    func binding(for row: TasksRowID) -> Invocation? {
        invocation?.row == row ? invocation : nil
    }

    /// A menu begins tracking during `event`. A binding holds only for the
    /// menu its own press opened; one opened any other way (keyboard,
    /// VoiceOver, the menu bar) ends it.
    func menuBegan(with event: NSEvent?) {
        guard let invocation, event.map({ $0.timestamp != invocation.pressedAt }) ?? true else { return }
        self.invocation = nil
    }

    /// The menu's command ran, or the page hid, changed tab or ended a
    /// drag: no binding outlives it.
    func endInvocation() {
        invocation = nil
    }

    /// What kind of press opens a context menu.
    enum MenuPress: Equatable {
        case none, secondary, control

        init(type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) {
            switch type {
            case .rightMouseDown: self = .secondary
            case .leftMouseDown where modifiers.intersection(.deviceIndependentFlagsMask).contains(.control): self = .control
            default: self = .none
            }
        }
    }

    /// A press, before SwiftUI sees it: a secondary click or Control-click
    /// on a row (below `minY`, the tabs' band) binds the menu about to open
    /// to that row, with the targets `select` returns (it selects the row
    /// unless it is part of the selection); any other press, or one off the
    /// rows or in another window, ends the previous binding.
    func press(_ event: NSEvent, tab: TasksTab, below minY: CGFloat, aboveBottom bottomBand: CGFloat = 0,
               select: (UUID) -> [UUID]) {
        guard MenuPress(type: event.type, modifiers: event.modifierFlags) != .none,
              let point = location(of: event), point.y >= minY,
              point.y <= (view?.bounds.height ?? .greatestFiniteMagnitude) - bottomBand,
              let id = row(at: point, in: tab) else {
            invocation = nil
            return
        }
        invocation = Invocation(row: TasksRowID(tab: tab, id: id), targets: select(id), pressedAt: event.timestamp)
    }

    /// Which cell reported each row's frame (`TasksCellReports`).
    private var frameOwners: [TasksRowID: ObjectIdentifier] = [:]

    func setFrame(_ frame: CGRect, for row: TasksRowID, from cell: TasksCellReports) {
        localFrames[row] = frame
        frameOwners[row] = ObjectIdentifier(cell)
        if rowHovers[row] !== cell.hover { addHover(cell.hover, for: row) }
        scheduleHoverUpdate()
    }

    /// A cell now draws another task (`TasksDoneSlots`): its frame moves to
    /// that task, and the task it drew keeps none unless another cell
    /// reported one since.
    func moveFrame(from old: TasksRowID, to new: TasksRowID, of cell: TasksCellReports) {
        removeFrame(for: old, of: cell)
        guard let frame = cell.frame else { return }
        setFrame(frame, for: new, from: cell)
    }

    /// A cell went: the frame it reported goes with it.
    func removeFrame(for row: TasksRowID, of cell: TasksCellReports) {
        guard frameOwners[row] == nil || frameOwners[row] == ObjectIdentifier(cell) else { return }
        localFrames[row] = nil
        frameOwners[row] = nil
        removeHover(for: row)
    }

    // MARK: - Hover: the list hover tracker (25 Nov 2026)

    /// The pointer moves over the page's own view (`TasksPointerProbeView`'s
    /// tracking area), and the list finds the row under it from the frames
    /// above: the rows hold no SwiftUI hover region, which SwiftUI
    /// hit-tests again after every layout of the list. Only the row the
    /// pointer enters or leaves is told (`AtticRowHover`).
    private var rowHovers: [TasksRowID: AtticRowHover] = [:]
    /// Hovered lines between the rows (a day's heading, the next event,
    /// Completed today), by their own keys: each with its tab and its
    /// local frame in the page.
    private var lineHovers: [AnyHashable: (tab: TasksTab, frame: CGRect, hover: AtticRowHover)] = [:]
    /// The row or line under the pointer, as last told.
    private(set) var hovered: AnyHashable?
    private weak var hoveredHover: AtticRowHover?
    /// The tab whose rows answer and its gate (the tint hold); nil while
    /// the page is not shown or the panel is hidden: nothing is hovered.
    var hoverScope: () -> (tab: TasksTab, gate: AtticRowHoverGate?)? = { nil }

    /// The page's scope: the tab shown, while Tasks is the page shown and
    /// the panel is up.
    static func hoverScope(model: TasksPageModel, gate: @escaping (TasksTab) -> AtticRowHoverGate?)
        -> () -> (tab: TasksTab, gate: AtticRowHoverGate?)? {
        { [weak model] in
            MainActor.assumeIsolated {
                guard let model, model.isPageShown, !model.isHidden else { return nil }
                return (model.tab, gate(model.tab))
            }
        }
    }
    /// The rows' visible part: below the tabs' band, above the bottom
    /// stack's (as a press, `press(_:tab:below:aboveBottom:)`).
    var hoverBand: () -> (top: CGFloat, bottom: CGFloat) = { (0, 0) }
    /// The pointer is over the page's view (its tracking area's last word).
    private(set) var pointerInView = false
    /// Tests: the pointer's point in the page, in place of the mouse.
    var pointerLocation: (() -> CGPoint?)?
    private var hoverUpdateQueued = false

    private func addHover(_ hover: AtticRowHover, for row: TasksRowID) {
        if let old = rowHovers[row], old !== hover, old === hoveredHover { dropHovered() }
        hover.space = TasksPage.slotSpace(row.tab)
        hover.onPartMoved = { [weak self] in self?.scheduleHoverUpdate() }
        rowHovers[row] = hover
    }

    private func removeHover(for row: TasksRowID) {
        guard let hover = rowHovers.removeValue(forKey: row) else { return }
        if hover === hoveredHover { dropHovered() }
    }

    /// A line between the rows that the pointer can hover, measured in
    /// `TasksPage.slotSpace(tab)`; nil: it went.
    func setLineHover(_ hover: AtticRowHover?, frame: CGRect?, for line: AnyHashable, tab: TasksTab) {
        // Each tab's copy is its own line (a page beside the one shown is
        // kept built with the same headings).
        let key = AnyHashable([AnyHashable(tab), line])
        if let hover, let frame {
            hover.space = TasksPage.slotSpace(tab)
            hover.onPartMoved = { [weak self] in self?.scheduleHoverUpdate() }
            lineHovers[key] = (tab, frame, hover)
        } else if let gone = lineHovers.removeValue(forKey: key), gone.hover === hoveredHover {
            dropHovered()
        }
        scheduleHoverUpdate()
    }

    /// The tracking area's word: the pointer moved over the page's view
    /// (`inside`), or left it.
    func pointerMoved(inside: Bool) {
        pointerInView = inside
        updateHover()
    }

    /// Looks again once this turn of the run loop is done (frames are
    /// reported one row at a time). `now`: at once. `refreshingPointer`:
    /// the page was shown under a pointer that has not moved.
    func scheduleHoverUpdate(now: Bool = false, refreshingPointer: Bool = false) {
        if refreshingPointer { refreshPointerInView() }
        if now { return updateHover() }
        guard !hoverUpdateQueued else { return }
        hoverUpdateQueued = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in self?.updateHover() }
    }

    /// Looks again each time the pager comes to rest: its travel moves the
    /// rows without a frame report (they are measured in the moving page),
    /// so the look a tab change queues runs while the new page is still
    /// about a page width off, and a still pointer would get no hover
    /// until it moved.
    func follow(_ motion: TasksPagerMotion) {
        MainActor.assumeIsolated { motion.onSettled = { [weak self] in self?.scheduleHoverUpdate() } }
    }

    /// Whether the pointer is over the page's view now, without an event
    /// (the page came up under it).
    func refreshPointerInView() {
        guard pointerLocation == nil, let view, let window = view.window else { return }
        pointerInView = view.bounds.contains(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    /// Finds the row or line under the pointer and tells it, and tells the
    /// one it left. While the tab's gate holds (a live scroll, the tint
    /// hold) nothing changes: the look is kept for the gate's release.
    func updateHover() {
        hoverUpdateQueued = false
        guard let scope = hoverScope() else { return setHovered(nil, nil, at: nil) }
        if let gate = scope.gate {
            let held = MainActor.assumeIsolated {
                guard gate.isHolding else { return false }
                gate.pointer(true, for: ObjectIdentifier(self)) { [weak self] _ in self?.updateHover() }
                return true
            }
            if held { return }
        }
        guard let point = hoverPoint() else { return setHovered(nil, nil, at: nil) }
        let local = CGPoint(x: point.x - pageOffset(scope.tab), y: point.y)
        if let id = row(at: point, in: scope.tab) {
            let row = TasksRowID(tab: scope.tab, id: id)
            return setHovered(row, rowHovers[row], at: local)
        }
        if let line = lineHovers.first(where: { $0.value.tab == scope.tab && $0.value.frame.contains(local) }) {
            return setHovered(line.key, line.value.hover, at: local)
        }
        setHovered(nil, nil, at: nil)
    }

    /// The pointer's point in the page, when it is over the rows' visible
    /// part of the page's view and no open card covers it (MENU-HOVER-BEHIND:
    /// a dropdown card is above the page in the same window, and hover
    /// answers as a click does).
    private func hoverPoint() -> CGPoint? {
        let point: CGPoint
        if let pointerLocation {
            guard let given = pointerLocation() else { return nil }
            point = given
        } else {
            guard pointerInView, let view, let window = view.window, window.isVisible else { return nil }
            point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard view.bounds.contains(point) else { return nil }
        }
        let band = hoverBand()
        let bottom = (view?.bounds.height ?? .greatestFiniteMagnitude) - band.bottom
        guard point.y >= band.top && point.y <= bottom else { return nil }
        if let view, let window = view.window {
            let covered = MainActor.assumeIsolated {
                AtticOverlayHostingView.covers(view.convert(point, to: nil), in: window)
            }
            if covered { return nil }
        }
        return point
    }

    /// The row or line under the pointer went: it is told so.
    private func dropHovered() {
        hoveredHover?.pointer(at: nil)
        hovered = nil
        hoveredHover = nil
    }

    private func setHovered(_ key: AnyHashable?, _ hover: AtticRowHover?, at point: CGPoint?) {
        if let old = hoveredHover, old !== hover { old.pointer(at: nil) }
        hovered = hover == nil ? nil : key
        hoveredHover = hover
        hover?.pointer(at: point)
    }

    /// Whether the pointer is over one of `tab`'s rows now.
    func isOverRow(on tab: TasksTab) -> Bool {
        guard let view, let window = view.window else { return false }
        let point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let dx = pageOffset(tab)
        return localFrames.contains { $0.key.tab == tab && $0.value.offsetBy(dx: dx, dy: 0).contains(point) }
    }

    /// The event's location in the page, or nil when it is another
    /// window's event or outside the page.
    func location(of event: NSEvent) -> CGPoint? {
        guard let view, let window = view.window, event.window === window else { return nil }
        let point = view.convert(event.locationInWindow, from: nil)
        return view.bounds.contains(point) ? point : nil
    }

    /// A plain left click in the list's space (below `top`, above the
    /// bottom stack) that no row holds.
    func isPlainPressOutsideRows(_ event: NSEvent, tab: TasksTab, top: CGFloat, bottomInset: CGFloat) -> Bool {
        guard event.type == .leftMouseDown,
              event.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
              let view, let point = location(of: event), point.y >= top, point.y <= view.bounds.height - bottomInset
        else { return false }
        return row(at: point, in: tab) == nil
    }

    /// A left press (not a Control-click, which opens the row's menu) in
    /// the list's space, inside a row's frame (the row and its quick
    /// look): that row. Frames alone: whether the press reached the list
    /// is the caller's question (`TasksRowFocusLink.reaches`).
    func pressedRow(_ event: NSEvent, tab: TasksTab, top: CGFloat, bottomInset: CGFloat) -> UUID? {
        guard event.type == .leftMouseDown, MenuPress(type: event.type, modifiers: event.modifierFlags) == .none,
              let view, let point = location(of: event), point.y >= top, point.y <= view.bounds.height - bottomInset else { return nil }
        return row(at: point, in: tab)
    }

    /// The row under `point` on page `tab`: the one whose frame holds it
    /// (the list's visible part; a row's frame is the row and its quick
    /// look). Only the page the person is on answers: a copy another page
    /// keeps of the same task, or a page beside it, is never under it.
    func row(at point: CGPoint, in tab: TasksTab) -> UUID? {
        let dx = pageOffset(tab)
        return localFrames.first {
            $0.key.tab == tab && $0.value.height < 2_000 &&
            $0.value.offsetBy(dx: dx, dy: 0).contains(point)
        }?.key.id
    }
}

extension TasksPointer: AtticDropLandingSource {
    var landingView: NSView? { view }
    func landingSlot(at point: CGPoint) -> CGRect? { dropLandingSlot?(point) }
}

/// A flipped, click-through view the size of the page: its coordinates are
/// the page's, so an event's location converts straight into them.
private struct TasksPointerProbe: NSViewRepresentable {
    let pointer: TasksPointer
    /// The rows' visible part, for the hover (`TasksPointer.hoverBand`):
    /// below the tabs' band, above the bottom stack's (read when asked).
    var hoverTop: CGFloat = 0
    var bottomInset: CGFloat = 0
    var bottomStack: TasksBottomStackHeight?

    func makeNSView(context: Context) -> TasksPointerProbeView {
        let view = TasksPointerProbeView()
        view.pointer = pointer
        pointer.view = view
        return view
    }

    func updateNSView(_ view: TasksPointerProbeView, context: Context) {
        view.pointer = pointer
        pointer.view = view
        pointer.hoverBand = { [hoverTop, bottomInset, bottomStack] in
            (hoverTop, bottomStack.map { TasksBottomBand.height(stack: $0.height, bottomInset: bottomInset) } ?? 0)
        }
    }
}

/// The page's own view: flipped and click-through, the size of the page,
/// so an event's location converts straight into the page. Its tracking
/// area tells the list where the pointer is (`TasksPointer.updateHover`).
/// A line between the rows that hovers (a day's heading, the next event,
/// Completed today): the list tells it when the pointer is over it
/// (`TasksPointer.setLineHover`), as it tells a row.
struct TasksLineHover: ViewModifier {
    let pointer: TasksPointer?
    let key: AnyHashable
    let tab: TasksTab
    @State private var line = Line()

    final class Line {
        lazy var hover = AtticRowHover()
        var frame: CGRect?
    }

    func body(content: Content) -> some View {
        content
            .environment(\.atticRowHover, pointer == nil ? nil : line.hover)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: TasksPage.slotSpace(tab)) } action: { [pointer, key, tab, line] frame in
                line.frame = frame
                pointer?.setLineHover(line.hover, frame: frame, for: key, tab: tab)
            }
            // A lazy line can come back at the same place, with no
            // geometry change to say so.
            .onAppear { [pointer, key, tab, line] in
                if let frame = line.frame { pointer?.setLineHover(line.hover, frame: frame, for: key, tab: tab) }
            }
            .onDisappear { [pointer, key, tab] in pointer?.setLineHover(nil, frame: nil, for: key, tab: tab) }
    }
}

final class TasksPointerProbeView: NSView {
    weak var pointer: TasksPointer?

    /// Moves and crossings, whether or not the app is active (the panel
    /// takes hover without the keyboard), over the view's visible part.
    static let hoverTracking: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard !trackingAreas.contains(where: { $0.owner === self }) else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: Self.hoverTracking, owner: self, userInfo: nil))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window { NotificationCenter.default.removeObserver(self, name: AtticOverlayHostingView.coveringDidChange, object: window) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTrackingAreas()
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(coveringDidChange),
                                                   name: AtticOverlayHostingView.coveringDidChange, object: window)
        }
        pointer?.scheduleHoverUpdate(refreshingPointer: true)
    }

    /// A card opened, moved or closed over the page: a still pointer may
    /// now be over it, or over a row again.
    @objc private func coveringDidChange(_ notification: Notification) {
        pointer?.scheduleHoverUpdate(refreshingPointer: true)
    }

    override func mouseEntered(with event: NSEvent) { pointer?.pointerMoved(inside: true) }
    override func mouseMoved(with event: NSEvent) { pointer?.pointerMoved(inside: true) }
    override func mouseExited(with event: NSEvent) { pointer?.pointerMoved(inside: false) }
}

/// What a task row shows (round 11): a row whose key is unchanged is not
/// rebuilt when the page's model changes elsewhere (a selection moving,
/// a keystroke in an editor). Its closures read the model when they run,
/// so skipping a rebuild never leaves one acting on stale state.
struct TasksRowKey: Equatable {
    let model: AtticTaskRowModel
    /// The row's saved status (`TasksListRow.status`). The leaf's commands follow it ("Add
    /// subtask", "Move up" and "Move down" only on an unfinished row), and a held tick's save
    /// changes it while what the row draws stays the same (PR 98 fix round 1).
    let status: TaskStatus
    let isSelected: Bool
    let selectionRun: AtticSelectionRun
    let isExpanded: Bool
    let isDropTarget: Bool
    let isFocused: Bool
    let tab: TasksTab
    let layout: PanelPageLayout
    /// A title editor or a picker is open on the row: it always redraws.
    let isLive: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        !lhs.isLive && !rhs.isLive && lhs.model == rhs.model && lhs.status == rhs.status && lhs.isSelected == rhs.isSelected
            && lhs.selectionRun == rhs.selectionRun && lhs.isExpanded == rhs.isExpanded && lhs.isDropTarget == rhs.isDropTarget
            && lhs.isFocused == rhs.isFocused && lhs.tab == rhs.tab
            // Native layout resizes the row. Its controls and callbacks
            // change only when the chrome insets change, not every pixel
            // of the panel size (owner F-14).
            && lhs.layout.chromeInsets == rhs.layout.chromeInsets
    }
}

/// A task row drawn only when its key changes (see `TasksRowKey`).
struct TasksRowSnapshot<Content: View>: View, Equatable {
    let key: TasksRowKey
    @ViewBuilder let content: () -> Content

    var body: some View { content() }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }
}

/// DropDelegate has no cancellation callback. The drop session supplies
/// its terminal event, including cancel without an exit.
private struct TasksFileDropDestination: ViewModifier {
    let delegate: TasksFileDropDelegate
    func body(content: Content) -> some View {
        content.onDrop(of: TaskDropContent.dropTypes, delegate: delegate)
            .onTaskFileDropEnded { delegate.clearTargets() }
            .onDisappear { delegate.clearTargets() }
    }
}

extension View {
    func tasksFileDrop(delegate: TasksFileDropDelegate) -> some View {
        modifier(TasksFileDropDestination(delegate: delegate))
    }
}

/// Files dropped on the Tasks page (round 11): the row under them takes
/// them. Files are accepted anywhere on the page, so the drop is followed
/// as it moves; only a row that can hold files highlights and takes them.
struct TasksFileDropDelegate: DropDelegate {
    let target: (CGPoint) -> UUID?
    let canAccept: (TaskDropContent, UUID) -> Bool
    let setTargeted: (UUID?) -> Void
    let perform: (TaskDropContent, [NSItemProvider], UUID) -> Void
    /// The add bar (O17-06): files dropped on it wait for the task being
    /// written. Files from outside only; a file row dragged from another
    /// task's list stays a row-to-row copy.
    var composer: Composer? = nil

    struct Composer {
        let contains: (CGPoint) -> Bool
        let setTargeted: (Bool) -> Void
        let perform: ([NSItemProvider]) -> Void
    }

    /// Whether the drop is over the add bar and the bar takes it.
    private func onComposer(_ info: DropInfo) -> Bool {
        guard let composer, composer.contains(info.location) else { return false }
        return TaskDropContent.classify(info) == .files
    }

    func clearTargets() {
        setTargeted(nil)
        composer?.setTargeted(false)
    }

    private func row(for info: DropInfo) -> (content: TaskDropContent, id: UUID)? {
        let content = TaskDropContent.classify(info)
        guard Self.takes(content), let id = target(info.location), canAccept(content, id) else { return nil }
        return (content, id)
    }

    /// Files from outside, or a verified file tile from another task.
    static func takes(_ content: TaskDropContent) -> Bool {
        content == .files || content == .attachmentCard
    }

    func validateDrop(info: DropInfo) -> Bool {
        Self.takes(TaskDropContent.classify(info))
    }

    func dropEntered(info: DropInfo) {
        _ = dropUpdated(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let found = row(for: info)
        setTargeted(found?.id)
        let composerTakes = found == nil && onComposer(info)
        composer?.setTargeted(composerTakes)
        return DropProposal(operation: found == nil && !composerTakes ? .forbidden : .copy)
    }

    func dropExited(info: DropInfo) {
        clearTargets()
    }

    func performDrop(info: DropInfo) -> Bool {
        clearTargets()
        guard let found = row(for: info) else {
            guard let composer, onComposer(info) else { return false }
            let providers = TaskDropContent.providers(for: .files, in: info)
            guard !providers.isEmpty else { return false }
            composer.perform(providers)
            return true
        }
        let providers = TaskDropContent.providers(for: found.content, in: info)
        guard !providers.isEmpty else { return false }
        perform(found.content, providers, found.id)
        return true
    }
}

/// A row's open date or tag list, and the tasks it changes.
struct TasksMetaPopover: Equatable {
    /// `move`: Move to Task… for the subtask in `targets` (control audit
    /// item 5), from its line in the quick look of row `id`.
    enum Kind { case date, tags, move }
    let id: UUID
    /// The page whose copy of the row opened it (a task can be listed by two).
    let tab: TasksTab
    let kind: Kind
    let targets: [UUID]
    var newTag = false
}

/// The bottom stack's measured height (see `TasksPage.bottomStack`).
@MainActor
final class TasksBottomStackHeight: ObservableObject {
    @Published var height: CGFloat = AtticControlSize.addBarHeight {
        didSet { scheduleMask() }
    }
    /// What the Clean cut preview mask uses: the height a moment later.
    /// The native viewport follows `height` immediately. Changing
    /// the lists' mask re-renders their layers (about 12 ms with 500 rows),
    /// so it follows the strip after the keystroke's frame, while the strip
    /// is still fading in, never inside it (round 4: the first keystroke).
    @Published private(set) var maskHeight: CGFloat = AtticControlSize.addBarHeight
    private var pending: DispatchWorkItem?

    private func scheduleMask() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.maskHeight != self.height else { return }
                self.maskHeight = self.height
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }
}

/// The bottom stack's band (round 7, R4): from the panel's bottom edge to
/// just above the top of what the stack shows (the add bar, the strip and
/// its gaps, a selection bar or paste offer), across the page's width. It
/// takes every press there, so nothing reaches a row scrolled beneath;
/// the stack's own controls sit above it and keep theirs.
struct TasksBottomBand: View {
    @ObservedObject var stack: TasksBottomStackHeight
    let bottomInset: CGFloat

    /// The band's height: the stack, its bottom margin, and half the gap
    /// the list keeps above it.
    nonisolated static func height(stack: CGFloat, bottomInset: CGFloat) -> CGFloat {
        max(stack, AtticControlSize.addBarHeight) + bottomInset + AtticPickerMetrics.stripToBar / 2
    }

    var body: some View {
        Color.clear
            .frame(height: Self.height(stack: stack.height, bottomInset: bottomInset))
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {}
            .gesture(DragGesture(minimumDistance: 0))
            .accessibilityHidden(true)
    }
}

/// Tells the shell how high its toast and notices must sit, from its own
/// small view (O17-02): one gap above the bottom stack as it is drawn (the
/// add bar, and its date and tags row, a selection bar or a paste offer
/// only while they show), so a toast sits close over a lone bar and rises
/// only with what the stack shows. The shell moves it with the strip's
/// spring, so it never jumps.
struct TasksNoticeClearance: View {
    @ObservedObject var stack: TasksBottomStackHeight
    /// The stack's bottom margin (`TasksPage.bottomInset`).
    let bottomInset: CGFloat
    /// The panel's content inset the shell already adds under its notices.
    let contentBottom: CGFloat

    /// The gap between a toast and the top of the bottom stack: the
    /// stack's own spacing between its controls.
    nonisolated static let gap = AtticSpacing.s8

    /// The clearance above the panel's content inset (pure, tested).
    nonisolated static func clearance(stack: CGFloat, bottomInset: CGFloat, contentBottom: CGFloat) -> CGFloat {
        max(0, bottomInset + max(stack, AtticControlSize.addBarHeight) + gap - contentBottom)
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .preference(key: PanelPageNoticeClearancePreferenceKey.self,
                        value: Self.clearance(stack: stack.height, bottomInset: bottomInset, contentBottom: contentBottom))
            .accessibilityHidden(true)
    }
}

#if DEBUG
extension TasksPage {
    static let exposesDragOutState = ProcessInfo.processInfo.environment["ATTIC_UI_TESTING"] == "1"
}

/// UI tests: the drags out of the panel (began, ended), as a 1 pt text.
private struct TasksDragOutStateProbe: View {
    @ObservedObject private var probe = TasksDragOut.Probe.shared

    var body: some View {
        let state = probe.state
        Text(verbatim: state)
            .font(.system(size: 1))
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .accessibilityIdentifier("tasks-drag-out-state")
            .accessibilityValue(state)
    }
}
#endif

/// A list's end room, plus the open "+" card's (P4). Only this observes the
/// card's room, so opening the card never rebuilds the page.
private struct TasksComposerRoomPadding: ViewModifier {
    let base: CGFloat
    let stack: CGFloat
    @Environment(\.panelComposerRoom) private var room

    func body(content: Content) -> some View {
        if let room {
            content.modifier(Observed(room: room, base: base, stack: stack))
        } else {
            content.padding(.bottom, base)
        }
    }

    private struct Observed: ViewModifier {
        @ObservedObject var room: PanelComposerRoom
        let base: CGFloat
        let stack: CGFloat

        func body(content: Content) -> some View {
            content.padding(.bottom, base + TasksViewport.composerExtra(room: room.height, stackHeight: stack))
        }
    }
}

extension View {
    /// The control layer remains outside the list's AppKit containers.
    func tasksListEdges(top: CGFloat, listTop: CGFloat,
                        bottomInset: CGFloat, bottomMargin: CGFloat, bottomClearance: CGFloat,
                        stack: TasksBottomStackHeight) -> some View {
        modifier(TasksListEdges(top: top, listTop: listTop, bottomInset: bottomInset,
                                bottomMargin: bottomMargin, bottomClearance: bottomClearance, stack: stack))
    }
}

/// Observes control-height changes only. Scroll offsets stay in AppKit:
/// neither the header, composer nor this modifier observes them.
private struct TasksListEdges: ViewModifier {
    let top: CGFloat
    let listTop: CGFloat
    let bottomInset: CGFloat
    let bottomMargin: CGFloat
    let bottomClearance: CGFloat
    @ObservedObject var stack: TasksBottomStackHeight

    @ViewBuilder
    func body(content: Content) -> some View {
            content
                .contentMargins(.top, listTop, for: .scrollContent)
                .contentMargins(.bottom, bottomMargin, for: .scrollContent)
                .contentMargins(.top, listTop, for: .scrollIndicators)
                .contentMargins(.bottom, bottomClearance, for: .scrollIndicators)
                .atticScrollEdgeEffect()
                // No mask: the rows stay visible under the tabs line,
                // blurred (owner, 2026-10-17), and under the bottom stack,
                // sharp (owner, 2026-10-22).
    }
}

/// The page's two backdrops, once for the whole pager (not per list): the
/// variable blur behind the header and the tabs line; behind the bottom
/// stack, as it is measured, only the Reduce Transparency surface (no
/// bottom blur, owner 2026-10-22).
struct TasksEdgeBackdrops: View {
    let top: CGFloat
    @ObservedObject var stack: TasksBottomStackHeight
    let bottomInset: CGFloat

    var body: some View {
        AtticEdgeBlurBackdrops(top: top, bottom: TasksViewport.controlsInset(stack: stack.height, bottomInset: bottomInset))
    }
}

/// Limit the three Tasks tabs at rest. A cross-page slide supplies its own
/// outer glass clip, so let the moving Tasks page draw across its local edges.
private struct TasksPagerWindowClip: ViewModifier {
    let transit: PanelPageTransit?

    func body(content: Content) -> some View {
        if let transit {
            content.modifier(Observing(transit: transit))
        } else {
            content.clipped()
        }
    }

    private struct Observing: ViewModifier {
        @ObservedObject var transit: PanelPageTransit

        func body(content: Content) -> some View {
            content.clipShape(HorizontalClip(extends: transit.sliding))
        }
    }

    /// While a slide moves, the clip reaches one page width past each
    /// side: the page's own width, from its frame, so the page never reads
    /// the panel's size (a size write does not re-run its body).
    private struct HorizontalClip: Shape {
        let extends: Bool

        func path(in rect: CGRect) -> Path {
            Path(rect.insetBy(dx: extends ? -rect.width : 0, dy: 0))
        }
    }
}

/// Resting room at the document's end, not a scroll content margin: a
/// content margin would enlarge the native pocket along with the gap.

/// The list viewport's geometry (owner fix 8, review 9), pure so the
/// clearance and the fade are tested directly.
enum TasksViewport {
    /// The bottom stack's room the lists always keep: the add bar, and the
    /// strip over it with its gap (it comes and goes with the draft).
    static let reservedStack = AtticControlSize.addBarHeight + AtticPickerMetrics.stripToBar + AtticPickerMetrics.stripHeight

    /// Below every control on the tabs line, including Find's taller field.
    static func controlsBottom(tabsTop: CGFloat) -> CGFloat {
        tabsTop
    }

    /// Bottom edge at the top of the visible stack. Idle, the composer
    /// keeps an empty strip-to-bar gap; it is not a control.
    static func controlsInset(stack: CGFloat, bottomInset: CGFloat) -> CGFloat {
        let idle = AtticControlSize.addBarHeight + AtticPickerMetrics.stripToBar
        let visible = stack <= idle + 0.5 ? AtticControlSize.addBarHeight : stack
        return max(visible, AtticControlSize.addBarHeight) + bottomInset
    }

    /// The tabs' plain text line, its underline included, down from the
    /// page's top.
    static func plainLine(tabsTop: CGFloat) -> ClosedRange<CGFloat> {
        tabsTop...(tabsTop + AtticLayout.pageTabsHeight + AtticPageTabsMetrics.underlineHeight + AtticPageTabsMetrics.underlineGap)
    }

    /// The bottom stack's floating edge: its top (the composer's strip
    /// included when shown).
    static func bottomEdges(stack: CGFloat, bottomInset: CGFloat) -> AtticFloatingEdges {
        AtticFloatingEdges(bottom: controlsInset(stack: stack, bottomInset: bottomInset))
    }

    /// Where the first row rests: the tabs, then 14.
    static func listTop(tabsTop: CGFloat) -> CGFloat {
        tabsTop + TasksDesignMetrics.listTopGap
    }

    /// Where the list's clip moves when the controls' bottom moves by
    /// `delta` (the tag chip row opening or closing, owner 2026-10-28):
    /// everything shown moves with it (at the top, the first row rests
    /// below the controls), within what can scroll.
    static func originAfterTopChange(originY: CGFloat, delta: CGFloat, newTopInset: CGFloat, maxY: CGFloat) -> CGFloat {
        min(max(originY - delta, -newTopInset), max(-newTopInset, maxY))
    }

    /// The room kept at the bottom: the measured bottom stack, its margin,
    /// and the 16 pt the list keeps from the bar.
    static func bottomClearance(stackHeight: CGFloat, bottomInset: CGFloat) -> CGFloat {
        max(stackHeight, AtticControlSize.addBarHeight) + bottomInset + AtticLayout.contentToAddBar
    }

    /// The open "+" card's extra room at the end of a list (Accepted
    /// 2026-11-03, P4): the card stands on the bar's row, so the list keeps
    /// the card's height clear instead of the bar's; nothing more when the
    /// bar's stack is taller already.
    static func composerExtra(room: CGFloat, stackHeight: CGFloat) -> CGFloat {
        max(0, room - max(stackHeight, AtticControlSize.addBarHeight))
    }

    /// The lists' bottom content margin: only the add bar's own zone. A
    /// scroll view takes no clicks in its content margins, so the rest of
    /// the clearance (the strip's room, a selection bar, the 16 pt gap) is
    /// room at the end of the list instead, and a row resting above the
    /// bar takes its click (round 6: Done's "Pay rent" did not).
    static func bottomMargin(bottomInset: CGFloat) -> CGFloat {
        AtticControlSize.addBarHeight + bottomInset
    }

    /// How to bring a row into the part of the list nothing covers (under
    /// the tabs, above the bottom stack), as the full margins used to.
    enum Reveal: Equatable {
        /// It is there already.
        case none
        /// Scroll as little as possible (above the list's top, or not laid
        /// out yet): the scroll view's own rule does it.
        case minimal
        /// Below the clear part: the row's point at this fraction lines up
        /// with the same fraction of the scroll view's visible part, which
        /// puts its bottom on the clearance line.
        case bottom(CGFloat)
    }

    /// How far the list moves for `reveal` (positive: its content moves
    /// up), for a row whose frame is known: the row's top to the list's
    /// top, or its bottom to the clear part's bottom. Nil: it stays.
    static func revealDelta(_ reveal: Reveal, frame: CGRect, viewport: CGFloat, listTop: CGFloat,
                            bottomClearance: CGFloat) -> CGFloat? {
        switch reveal {
        case .none: nil
        case .minimal: frame.minY - listTop
        case .bottom: frame.maxY - (viewport - bottomClearance)
        }
    }

    /// `frame` is the row in the page (nil when not laid out), `height`
    /// its height, `viewport` the page's height.
    static func reveal(frame: CGRect?, height: CGFloat, viewport: CGFloat, listTop: CGFloat,
                       bottomMargin: CGFloat, bottomClearance: CGFloat) -> Reveal {
        guard let frame, viewport > 0 else { return .minimal }
        let clearBottom = viewport - bottomClearance
        if frame.minY < listTop - 0.5 { return .minimal }
        if frame.maxY <= clearBottom + 0.5 { return .none }
        // The visible part runs from the top margin to the bottom margin;
        // the room at the end of the list lies inside it.
        let visible = viewport - bottomMargin - listTop
        let room = bottomClearance - bottomMargin
        guard visible - height > 0 else { return .minimal }
        return .bottom(min(max((visible - room - height) / (visible - height), 0), 1))
    }

    /// The top controls (the header and the tabs line, Find's taller
    /// field included): the rows run on under them, visible through the
    /// blur (owner, 2026-10-17; it replaces the fade of 10-14 and N-6 D).
    static func topEdges(tabsTop: CGFloat) -> AtticFloatingEdges {
        AtticFloatingEdges(top: controlsBottom(tabsTop: tabsTop))
    }
}

/// The lists' scroll proxies while they are built (not observed): the
/// page scrolls a list to a `show`'s row through them (round 10).
@MainActor
final class TasksListProxies {
    var lists: [TasksTab: ScrollViewProxy] = [:]
    /// Each built list's AppKit scroll view (`TasksScrollKeeper`).
    private var scrollViewRefs: [TasksTab: WeakScrollView] = [:]

    var scrollViews: [TasksTab: NSScrollView] {
        get { scrollViewRefs.compactMapValues(\.view) }
        set { scrollViewRefs = newValue.mapValues { WeakScrollView(view: $0) } }
    }

    private struct WeakScrollView {
        weak var view: NSScrollView?
    }

    /// Each list's reveal glide (`TasksScrollGlide`).
    private var glides: [TasksTab: TasksScrollGlide] = [:]

    func glide(for tab: TasksTab) -> TasksScrollGlide {
        if let glide = glides[tab] { return glide }
        let glide = TasksScrollGlide()
        glides[tab] = glide
        return glide
    }

    /// Each list's row hover gate (17 Nov, the tint hold): held by the
    /// list's `TasksScrollKeeper` while it scrolls, read by its rows.
    private var hoverGates: [TasksTab: AtticRowHoverGate] = [:]

    func hoverGate(for tab: TasksTab) -> AtticRowHoverGate {
        if let gate = hoverGates[tab] { return gate }
        let gate = AtticRowHoverGate()
        hoverGates[tab] = gate
        return gate
    }

    /// Lets every list's rows hover again (a gesture the pager took from a
    /// list ended: the list may never hear its live scroll end).
    func releaseRowHover() {
        hoverGates.values.forEach { $0.release() }
    }

    // MARK: Scrollers (owner, 2026-10-01)

    /// The lists' scrollers are hidden while a page swipe may be under
    /// way, and come back for vertical scrolling.
    private(set) var scrollersHidden = false
    private var showWork: DispatchWorkItem?

    func apply(_ change: TasksScrollerRule.Change) {
        switch change {
        case .keep:
            return
        case .hide:
            showWork?.cancel()
            setScrollersHidden(true)
        case .show:
            showWork?.cancel()
            setScrollersHidden(false)
        case .showLater:
            guard scrollersHidden else { return }
            showWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.setScrollersHidden(false) }
            }
            showWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + TasksScrollerRule.showDelay, execute: work)
        }
    }

    private func setScrollersHidden(_ hidden: Bool) {
        scrollersHidden = hidden
        for scroll in scrollViews.values {
            TasksScrollKeeper.styleScrollers(of: scroll, hidden: hidden)
        }
    }
}

/// When the lists' scrollers show (owner, 2026-10-01: a thick, permanent
/// scroller, and a tall thumb during page swipes): thin overlay scrollers
/// whatever the system's "Show scroll bars" setting, shown by AppKit only
/// while a list scrolls, and hidden from the moment two fingers touch until
/// the gesture turns out vertical, so a page swipe never shows one.
enum TasksScrollerRule {
    enum Change: Equatable { case keep, hide, show, showLater }

    /// After a gesture that was not a vertical scroll ends, how long before
    /// the scrollers may show again (any flash AppKit began while they were
    /// hidden has faded by then).
    static let showDelay: TimeInterval = 1.0

    static func change(phase: TasksPagerSwipe.Sample.Phase, momentum: Bool,
                       axis: TasksPagerSwipe.Axis?) -> Change {
        if momentum { return .keep }
        switch phase {
        case .mayBegin:
            return .hide
        case .began, .changed:
            switch axis {
            case .vertical?, .foreign?: return .show
            case .undecided?, .horizontal?, .turned?, .cancelled?, .closing?: return .hide
            case nil: return .keep
            }
        case .ended, .cancelled:
            return axis == .vertical ? .keep : .showLater
        case .none:
            // A mouse wheel: an ordinary vertical scroll.
            return .show
        }
    }
}

// MARK: - Tab order (A10)

/// One linear pass for a list's selection geometry. Lazy cells consume the
/// resulting constant-time lookup instead of scanning the list on every draw.
enum TasksSelectionRuns {
    static func make(ids: [UUID], selected: Set<UUID>, expanded: Set<UUID>) -> [UUID: AtticSelectionRun] {
        guard selected.count > 1 else { return [:] }
        var runs: [UUID: AtticSelectionRun] = [:]
        runs.reserveCapacity(selected.count)
        for (index, id) in ids.enumerated() where selected.contains(id) {
            let above = index > 0 && selected.contains(ids[index - 1]) && !expanded.contains(ids[index - 1])
            let below = index + 1 < ids.count && selected.contains(ids[index + 1]) && !expanded.contains(id)
            switch (above, below) {
            case (false, false): runs[id] = .single
            case (false, true): runs[id] = .first
            case (true, true): runs[id] = .middle
            case (true, false): runs[id] = .last
            }
        }
        return runs
    }
}

/// The stop Tab last sent the keyboard to (`TasksPage.settleKeyboard`).
@MainActor
final class TasksTabTarget {
    private(set) var stop: TasksTabStop?
    private(set) var generation: UInt64 = 0

    func request(_ stop: TasksTabStop) {
        generation &+= 1
        self.stop = stop
    }

    func cancel() {
        generation &+= 1
        stop = nil
    }

    func isCurrent(_ stop: TasksTabStop, generation: UInt64) -> Bool {
        self.generation == generation && self.stop == stop
    }

    /// The focusable controls use the main queue so they can arm after the
    /// current field resigns. The pending handoff belongs to this Tab move.
    func queueControlFocus(_ target: AnyHashable, for stop: TasksTabStop, in tab: TasksTab,
                           model: TasksPageModel, requests: AtticFocusRequests) {
        let requestedGeneration = generation
        DispatchQueue.main.async {
            guard self.isCurrent(stop, generation: requestedGeneration),
                  model.tab == tab, model.isPageShown else { return }
            requests.focus(target)
        }
    }
}

/// One stop of the Tasks page's own Tab order.
enum TasksTabStop: Hashable {
    case find
    case row(UUID)
    case subtask(UUID)
    case addBar
    case strip(AtticStripFocusID)
    /// In the panel: the shared bar's "+" (the card replaces the add bar).
    case plus
    /// The tag bar's "#" (or its picked tags), before "+" (13 Nov).
    case tagKey
    /// The open tag bar's Any · All switch, while it shows.
    case tagMatch
}

/// The Tasks page's Tab order (A10), restoring Phase 1's: top to bottom as
/// drawn, every stop visible. Find while it shows on the tabs' line; each
/// row of the page shown (the filtered rows when a query or a view narrows
/// it), with its open subtask lines; the add bar;
/// then the strip's buttons while a draft shows them and keyboard
/// navigation is on (buttons are Tab stops on the Mac only then). Tab after
/// the last stop goes round to the first: never to an unseen stop.
enum TasksTabOrder {
    static func stops(find: Bool, rows: [(id: UUID, subtasks: [UUID])], strip: Bool,
                      plus: Bool = false, tagKey: Bool = false, tagMatch: Bool = false) -> [TasksTabStop] {
        var stops: [TasksTabStop] = find ? [.find] : []
        for row in rows {
            stops.append(.row(row.id))
            stops.append(contentsOf: row.subtasks.map(TasksTabStop.subtask))
        }
        if plus {
            // The bottom bar, left to right: "#" (and the open bar's
            // Any · All), then "+".
            if tagKey {
                stops.append(.tagKey)
                if tagMatch { stops.append(.tagMatch) }
            }
            stops.append(.plus)
            return stops
        }
        stops.append(.addBar)
        if strip { stops.append(contentsOf: AtticStripFocusID.all.map(TasksTabStop.strip)) }
        return stops
    }

    /// The stop after (or, `forward` false, before) `current`, round the
    /// ends; from nowhere on the page, the first (or the last).
    static func next(after current: TasksTabStop?, in stops: [TasksTabStop], forward: Bool) -> TasksTabStop? {
        guard !stops.isEmpty else { return nil }
        guard let current, let index = stops.firstIndex(of: current) else { return forward ? stops.first : stops.last }
        return stops[(index + (forward ? 1 : stops.count - 1)) % stops.count]
    }

    /// Whether the keyboard moves from a row (or a subtask line) to the
    /// stop next to it in the list, not round the end and not from a field:
    /// that row is built and the list's own reveal is enough.
    static func isListNeighbour(_ current: TasksTabStop?, of stop: TasksTabStop, in stops: [TasksTabStop]) -> Bool {
        switch current {
        case .row?, .subtask?: break
        default: return false
        }
        guard let current, let a = stops.firstIndex(of: current), let b = stops.firstIndex(of: stop) else { return false }
        return abs(a - b) == 1
    }

    /// The row whose quick look holds subtask `id`.
    static func parent(of id: UUID, in stops: [TasksTabStop]) -> UUID? {
        guard let index = stops.firstIndex(of: .subtask(id)) else { return nil }
        for stop in stops[..<index].reversed() { if case let .row(row) = stop { return row } }
        return nil
    }
}

/// The editor's shorthand chips and text refresh at the row boundary.
/// The closure reads the live draft each time this observer redraws.
private struct TasksTitleDraftView<Content: View>: View {
    @ObservedObject var draft: TasksTitleDraftState
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

private struct TasksSubtaskDraftView<Content: View>: View {
    @ObservedObject var draft: TasksSubtaskDraftState
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The Tasks page's key handler, held in a box the page keeps. A handler
/// closure that captured the page itself was a new value on every body
/// pass, and `.onKeyPress` then wrote a new environment below it each time:
/// same contents, new storage, so every view down to the tabs' kept hosts
/// took it as a change (board SPEED-KEPTHOST-ENV-REROOT; the lead, LOG
/// 24 Nov 06:36). The page hands the box its current handler on every pass.
/// One key box per tab (`TasksPageKeyHandler`), which the page hands each
/// pass's handler, so each tab's `.onKeyPress` captures one reference.
@MainActor final class TasksTabKeyHandlers {
    private let boxes: [TasksTab: TasksPageKeyHandler] =
        Dictionary(uniqueKeysWithValues: TasksTab.allCases.map { ($0, TasksPageKeyHandler()) })

    subscript(tab: TasksTab) -> TasksPageKeyHandler { boxes[tab]! }

    func hand(_ handler: (TasksTab) -> ((KeyPress) -> KeyPress.Result)?) {
        for (tab, box) in boxes { box.handle = handler(tab) }
    }
}

@MainActor final class TasksPageKeyHandler {
    var handle: ((KeyPress) -> KeyPress.Result)?

    #if DEBUG
    /// Every box alive, held weakly (tests read what each still holds).
    static let live = NSHashTable<TasksPageKeyHandler>.weakObjects()
    init() { Self.live.add(self) }
    #else
    init() {}
    #endif

    func press(_ press: KeyPress) -> KeyPress.Result {
        let result = handle?(press) ?? .ignored
        #if DEBUG
        TasksPageRenderProbe.lastKeyResult = result
        #endif
        return result
    }
}

#if DEBUG
/// What the page's body last read, and how often it ran (the tab-stall
/// guard, host-boundary.md §5.1, TAB-STALL).
@MainActor enum TasksPageRenderProbe {
    static var lastTab: TasksTab?
    static var bodyRuns = 0
    /// Runs of the Now and Later list's body (`TasksListBody`, Option A).
    static var listBodyRuns = 0
    /// Runs of the Done page's body (content-scale guards).
    static var doneBodyRuns = 0
    /// New environments below the page's key handler.
    static var environmentsBelowKeys = 0
    /// The same count below the tabs' key handlers.
    static var environmentsBelowTabKeys = 0
    /// Keys that reached `pageKey`, and the page's `onDisappear` runs.
    static var pageKeys = 0
    static var disappearances = 0
    /// What the page's handler answered the last key.
    static var lastKeyResult: KeyPress.Result?
    /// The tab being set, from its `willSet` until the set is over: a body
    /// that runs then runs inside the tab's announcement.
    static var settingTab: TasksTab?
    /// Reads inside the announcement, and those that saw the old tab.
    static var announcedReads = (page: 0, tabBar: 0)
    static var staleReads = (page: 0, tabBar: 0)
    static func rendered(_ tab: TasksTab) {
        lastTab = tab
        bodyRuns += 1
        if let setting = settingTab {
            announcedReads.page += 1
            if tab != setting { staleReads.page += 1 }
        }
    }
    /// The held row being released, from its send until the release is
    /// over: the page's body and a tab's list that read `held` then read it
    /// inside the send, and those that still saw the row held read it stale.
    static var releasingHold: UUID?
    static var heldReads = (page: 0, list: 0)
    static var staleHeldReads = (page: 0, list: 0)
    static func readHeld(_ model: TasksPageModel, list: Bool) {
        guard let id = releasingHold else { return }
        let stale = model.held[id] != nil
        if list { heldReads.list += 1; if stale { staleHeldReads.list += 1 } }
        else { heldReads.page += 1; if stale { staleHeldReads.page += 1 } }
    }
    static func tabBarRendered(_ tab: TasksTab) {
        if let setting = settingTab {
            announcedReads.tabBar += 1
            if tab != setting { staleReads.tabBar += 1 }
        }
    }
}
#endif
