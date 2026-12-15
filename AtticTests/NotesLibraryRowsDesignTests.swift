import AppKit
import SwiftData
import SwiftUI
import XCTest
@testable import Attic

/// The owner's panel design for All notes (2026-10-27/28, Notes rows
/// option 4a): rows with a page thumbnail, time · first #tag · snippet,
/// no task status; foldable sections; the "•••" menu; thumbnails drawn
/// once per note revision.
@MainActor
final class NotesLibraryRowsDesignTests: XCTestCase {
    private var store: NoteStore!

    override func setUp() async throws {
        store = try makeTestNoteStore(attachmentFileStore: makeTestAttachmentFileStore())
    }

    @discardableResult
    private func create(_ title: String, _ body: String = "", tags: [String] = []) throws -> UUID {
        let blocks: [NoteBlock] = body.isEmpty ? [.text(title)] : [.text(title), .text(body)]
        guard case let .success((id, _)) = store.createDocumentNote(id: UUID(), document: NoteDocument(blocks: blocks),
                                                                   tags: tags.isEmpty ? nil : tags) else {
            throw NSError(domain: "create", code: 1)
        }
        return id
    }

    private func library() -> NotesLibraryModel { NotesLibraryModel(search: { _ in [] }, store: store) }

    func testSW04ArrowNavigationReusesOrderedIDsUntilRowsChange() throws {
        let first = try create("first")
        _ = try create("second")
        let model = library()
        var groups = model.unfolded(model.groups(store: store, drafts: [], prepareSummaries: false))
        for _ in 0..<20 { model.moveHighlight(by: 1, in: groups, from: nil) }
        XCTAssertEqual(model.navigationBuildCount, 1)
        _ = try create("third")
        groups = model.unfolded(model.groups(store: store, drafts: [], prepareSummaries: false))
        model.moveHighlight(by: -1, in: groups, from: first)
        XCTAssertEqual(model.navigationBuildCount, 2, "a changed inventory must rebuild the navigation index")
    }

    // MARK: Line two

    func testTheRowShowsTheFirstTagSkippingTheFilteredOne() throws {
        XCTAssertEqual(NotesLibraryModel.firstTag(["launch", "work"], filter: .none), "launch")
        XCTAssertEqual(NotesLibraryModel.firstTag(["launch", "work"], filter: TagPicks(["launch"])), "work")
        XCTAssertNil(NotesLibraryModel.firstTag(["launch"], filter: TagPicks(["launch"])))
        XCTAssertNil(NotesLibraryModel.firstTag([], filter: .none))

        let id = try create("Launch plan", "Kyoto offsite agenda", tags: ["launch", "work"])
        let model = library()
        let row = try XCTUnwrap(model.groups(store: store, drafts: []).flatMap(\.rows).first { $0.id == id })
        var details = model.libraryRow(row, store: store)
        XCTAssertEqual(details.tag, "launch")
        XCTAssertEqual(details.row.preview, "Kyoto offsite agenda")
        XCTAssertEqual(details.thumbnail, NoteThumbnailContent(title: "Launch plan", text: "Kyoto offsite agenda", hasImages: false))
        model.tagPicks = TagPicks(["launch"])
        details = model.libraryRow(row, store: store)
        XCTAssertEqual(details.tag, "work")
    }

    // MARK: Sections

    func testAFoldedSectionKeepsItsHeaderAndLeavesTheKeyboardsList() throws {
        let pinned = try create("Pinned note")
        let today = try create("Today note")
        XCTAssertTrue(store.setPinned(true, noteID: pinned))
        let model = library()
        let groups = model.groups(store: store, drafts: [])
        XCTAssertEqual(groups.map(\.id), ["pinned", "today"])
        XCTAssertEqual(model.unfolded(groups).map(\.id), ["pinned", "today"])

        model.highlightedID = pinned
        model.toggleGroup("pinned", in: groups)
        XCTAssertEqual(model.foldedGroups, ["pinned"])
        XCTAssertNil(model.highlightedID, "a folded row can't keep the keyboard")
        XCTAssertEqual(model.unfolded(groups).map(\.id), ["today"])
        // The header still counts its rows.
        XCTAssertEqual(model.groups(store: store, drafts: []).map(\.id), ["pinned", "today"])

        model.moveHighlight(by: 1, in: model.unfolded(groups), from: nil)
        XCTAssertEqual(model.highlightedID, today)
        model.moveHighlight(by: -1, in: model.unfolded(groups), from: nil)
        XCTAssertEqual(model.highlightedID, today, "↑ never reaches a folded row")

        model.toggleGroup("pinned", in: groups)
        XCTAssertTrue(model.foldedGroups.isEmpty)
        XCTAssertEqual(model.highlightedID, today)
        XCTAssertEqual(model.orderedIDs(model.unfolded(groups)), [pinned, today])
    }

    // MARK: The "•••" menu

    private func controller() -> NotesPageController {
        NotesPageController(store: store,
            journal: NoteDraftJournal(directory: ownedTemporaryDirectory(prefix: "OneItemLibrary")), defaults: nil,
            saveDelay: .seconds(600), durabilityDelay: .seconds(600))
    }

    private func rowCommands(_ id: UUID, controller: NotesPageController, tasks: TaskStore? = nil,
                             delete: @escaping (UUID) -> Void) -> [AtticMenuCommand] {
        NotesEditorPage.libraryRowCommands(id, noteStore: store, controller: controller, taskStore: tasks,
            picked: .none, hue: { _ in nil }, filter: { _ in }, open: { _ in }, delete: delete)
    }

    func testOrdinaryNoteHoverMenuUsesRealLibraryCommands() async throws {
        let id = try create("Groceries", "Milk and eggs"), controller = self.controller()
        var added: [UUID] = [], deleted: [UUID] = []
        controller.makeTaskFromNote = { added.append($0) }
        let commands = rowCommands(id, controller: controller, delete: { deleted.append($0) })
        let menu = NotesLibraryView.hoverMenu(commands, pinned: false)
        XCTAssertEqual(menu.map(\.title), ["Pin", "Add to Tasks", "Delete"])
        XCTAssertEqual(menu.map(\.identifier), ["notes-row-pin", "one-item-add-to-tasks", "notes-row-delete"])
        XCTAssertEqual(menu.map(\.isDestructive), [false, false, true])
        XCTAssertTrue(menu[2].startsSection)
        XCTAssertEqual(menu[2].shortcut, commands.last?.shortcut)
        menu[1].action()
        for _ in 0..<100 where added.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(added, [id], "runs the real library producer's Add to Tasks")
        menu[2].action()
        XCTAssertEqual(deleted, [id])
    }

    func testTaskWritingHoverMenuUsesRealLibraryCommands() throws {
        let context = ModelContext(store.container)
        let task = TaskItem(title: "Plan the offsite")
        context.insert(task)
        try context.save()
        let id = UUID()
        _ = try store.createDocumentNote(id: id, document: NoteDocument(blocks: [.text(task.title), .text("Book the boathouse")]),
                                         taskOwner: task.id).get()
        XCTAssertTrue(store.setPinned(true, noteID: id))
        let controller = self.controller(), tasks = TaskStore(container: store.container)
        var removed: [UUID] = [], deleted: [UUID] = []
        controller.removeFromTasks = { removed.append($0) }
        let menu = NotesLibraryView.hoverMenu(rowCommands(id, controller: controller, tasks: tasks,
            delete: { deleted.append($0) }), pinned: true)
        XCTAssertEqual(menu.map(\.title), ["Unpin", "Remove from Tasks", "Delete"])
        XCTAssertFalse(menu[1].isDestructive)
        menu[1].action(); menu[2].action()
        XCTAssertEqual(removed, [task.id])
        XCTAssertEqual(deleted, [id])
    }

    func testCommandReturnUsesTheNotesKeyHandlerButPlainReturnKeepsItsBaseScope() throws {
        let id = try create("Selected note", "Writing")
        let controller = NotesPageController(store: store,
            journal: NoteDraftJournal(directory: ownedTemporaryDirectory(prefix: "OneItemKeys")), defaults: nil,
            saveDelay: .seconds(600), durabilityDelay: .seconds(600))
        XCTAssertTrue(controller.open(noteID: id))
        XCTAssertTrue(controller.showLibrary())
        let model = library(), keys = NotesLibraryKeys()
        var opened: [UUID] = []
        let view = NotesLibraryView(model: model, controller: controller, store: store,
            layout: PanelPageLayout(cornerSize: 28, panelSize: CGSize(width: 320, height: 460)),
            bottomClearance: 0, searchFocused: .constant(false), searchOpen: .constant(false),
            rowCommands: { _ in [] }, libraryCommands: { [] }, onOpen: { opened.append($0) },
            onDelete: { _ in }, onBack: {}, keys: keys)
        let host = NSHostingView(rootView: view.frame(width: 320, height: 460))
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 320, height: 460),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        let handler = try XCTUnwrap(keys.handler, "the mounted library's real key handler")
        func key(_ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
        }
        XCTAssertNil(model.highlightedID)
        XCTAssertEqual(controller.librarySelectionID, id)
        XCTAssertTrue(handler(try key([])), "plain Return opens the selected item: no control has the keyboard (AUDIT-N-40)")
        XCTAssertEqual(opened, [id])
        opened = []
        XCTAssertTrue(handler(try key(.command)))
        XCTAssertEqual(opened, [id], "⌘Return opens the selected item")
        model.highlightedID = id
        XCTAssertTrue(handler(try key([])), "a keyboard-highlighted row still opens on Return")
        XCTAssertEqual(opened, [id, id])
    }

    // MARK: AUDIT-N-40: whose Return it is

    /// All notes mounted with a note selected, beside a SwiftUI control and
    /// an AppKit field, answering its real keys.
    @MainActor
    private final class ReturnRig {
        let model: NotesLibraryModel
        let window: NSWindow
        let host: NSHostingView<AnyView>
        let keys = NotesLibraryKeys()
        /// A field of the window's own (a rename, say).
        let field = NSTextField(frame: CGRect(x: 10, y: 10, width: 120, height: 22))
        private(set) var opened: [UUID] = []
        private(set) var created: [String] = []

        init(store: NoteStore, controller: NotesPageController, searchFocused: Bool = false, composerOpen: Bool = false,
             matches: Set<UUID> = []) {
            model = NotesLibraryModel(search: { _ in matches }, store: store)
            window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 320, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            host = NSHostingView(rootView: AnyView(EmptyView()))
            let keys = self.keys
            let view = NotesLibraryView(model: model, controller: controller, store: store,
                layout: PanelPageLayout(cornerSize: 28, panelSize: CGSize(width: 320, height: 460)),
                bottomClearance: 0, searchFocused: .constant(searchFocused), searchOpen: .constant(searchFocused),
                rowCommands: { _ in [] }, libraryCommands: { [] }, onOpen: { [weak self] in self?.opened.append($0) },
                onDelete: { _ in }, onBack: {}, onCreate: { [weak self] title, _ in self?.created.append(title) }, keys: keys)
                .environment(\.panelComposer, composerOpen ? PanelComposerRoute(open: { _, _ in }, isOpen: { true }) : nil)
            host.rootView = AnyView(VStack(spacing: 0) {
                view.frame(width: 320, height: 460)
                // `.edit`: takes the keyboard with Full Keyboard Access off too.
                Text(verbatim: "A control").frame(width: 120, height: 30).focusable(true, interactions: .edit)
            })
            window.contentView = host
            host.addSubview(field)
            waitForTestOperation("the library listening for its keys") {
                host.layoutSubtreeIfNeeded()
                return keys.handler != nil && keys.window === window
            }
        }

        func close() { window.contentView = nil; window.close() }

        /// Return, as the library's key monitor gets it. True when the library used it.
        func pressReturn() throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36))
            return try XCTUnwrap(keys.handler)(event)
        }

        /// The views SwiftUI makes for its focusable controls, outside the AppKit field.
        var controls: [NSView] {
            func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
            return host.subviews.flatMap(all).filter {
                !$0.isDescendant(of: field) && !($0 is NSScrollView) && !($0 is NSClipView) && $0.acceptsFirstResponder
            }
        }
    }

    /// Two notes, the first one selected.
    private func returnScene() throws -> (selected: UUID, other: UUID, controller: NotesPageController) {
        let selected = try create("Selected note", "Writing"), other = try create("Other note", "Writing")
        let controller = self.controller()
        XCTAssertTrue(controller.open(noteID: selected))
        XCTAssertTrue(controller.showLibrary())
        XCTAssertEqual(controller.librarySelectionID, selected)
        return (selected, other, controller)
    }

    func testReturnOpensTheSelectedNoteWhileTheKeyboardRestsWithThePage() throws {
        let (selected, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        XCTAssertTrue(rig.window.firstResponder === rig.window, "no one has the keyboard")
        XCTAssertTrue(try rig.pressReturn())
        XCTAssertTrue(rig.window.makeFirstResponder(rig.host), "the page's own hosting view has it, as in the panel")
        XCTAssertTrue(try rig.pressReturn())
        XCTAssertEqual(rig.opened, [selected, selected])
    }

    func testReturnStaysWithAFocusedControl() throws {
        let (_, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        let controls = rig.controls
        XCTAssertFalse(controls.isEmpty, "SwiftUI's focusable control is a responder of its own")
        for control in controls {
            XCTAssertTrue(rig.window.makeFirstResponder(control))
            guard rig.window.firstResponder === control else { continue }
            XCTAssertFalse(try rig.pressReturn(), "\(type(of: control)) keeps its Return")
        }
        XCTAssertTrue(rig.opened.isEmpty)
    }

    func testReturnStaysWithAFieldBeingEditedAndWithMarkedText() throws {
        let (_, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        XCTAssertTrue(rig.window.makeFirstResponder(rig.field))
        let editor = try XCTUnwrap(rig.window.firstResponder as? NSTextView, "the field is being edited")
        XCTAssertFalse(try rig.pressReturn(), "a rename's Return ends the rename")
        editor.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertFalse(try rig.pressReturn(), "Return confirms the composition")
        XCTAssertTrue(rig.opened.isEmpty)
    }

    func testReturnStaysWithTheTagBarWhileItHasTheKeyboard() throws {
        let (selected, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        let bar = PanelTagBarState()
        bar.open(cursor: .all)
        XCTAssertFalse(try rig.pressReturn())
        XCTAssertTrue(rig.opened.isEmpty)
        bar.close()
        XCTAssertTrue(try rig.pressReturn())
        XCTAssertEqual(rig.opened, [selected])
    }

    func testReturnStaysWithAnOpenMenuAndAnOpenPopOver() throws {
        let (_, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        let ordersFront = AtticGlassMenu.ordersCardsFront
        AtticGlassMenu.ordersCardsFront = false
        var used: Bool?
        AtticGlassMenu.testDriver = { menu in
            XCTAssertTrue(AtticGlassMenu.current === menu)
            used = try? rig.pressReturn()
        }
        defer { AtticGlassMenu.testDriver = nil; AtticGlassMenu.ordersCardsFront = ordersFront }
        AtticGlassMenu.popUp([AtticMenuCommand(verbatim: "Options") {}], in: rig.host, placement: .below(rig.field.frame), opener: nil)
        XCTAssertEqual(used, false, "an open menu's Return chooses its row")

        let popOver = NSPanel(contentRect: CGRect(x: -4000, y: -4000, width: 80, height: 40),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        popOver.isReleasedWhenClosed = false
        AtticTextInput.notePopover(popOver)
        popOver.orderFront(nil)
        defer { popOver.close() }
        XCTAssertTrue(AtticTextInput.isPopoverOpen)
        XCTAssertFalse(try rig.pressReturn(), "an open pop-over keeps its Return")
        XCTAssertTrue(rig.opened.isEmpty)
    }

    func testReturnStaysWithTheOpenComposer() throws {
        let (_, _, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller, composerOpen: true)
        defer { rig.close() }
        XCTAssertFalse(try rig.pressReturn())
        XCTAssertTrue(rig.opened.isEmpty)
    }

    func testReturnInTheSearchFieldKeepsItsMeaning() throws {
        let (_, other, controller) = try returnScene()
        let empty = ReturnRig(store: store, controller: controller, searchFocused: true)
        defer { empty.close() }
        XCTAssertFalse(try empty.pressReturn(), "an empty search's Return never opens the selected note")
        empty.model.query = "kyoto"
        waitForTestOperation("the search that finds nothing") { empty.model.matchedQuery == "kyoto" && empty.model.searchState == .idle }
        XCTAssertTrue(try empty.pressReturn())
        XCTAssertEqual(empty.created, ["kyoto"], "Return still makes the note a search without a match names")
        XCTAssertTrue(empty.opened.isEmpty)

        let found = ReturnRig(store: store, controller: controller, searchFocused: true, matches: [other])
        defer { found.close() }
        found.model.query = "other"
        waitForTestOperation("the search that finds one") { found.model.matchedQuery == "other" && found.model.searchState == .idle }
        XCTAssertTrue(try found.pressReturn())
        XCTAssertEqual(found.opened, [other], "the first result wins over the selected note")
    }

    func testReturnOpensTheArrowsRowBeforeTheSelectedNote() throws {
        let (_, other, controller) = try returnScene()
        let rig = ReturnRig(store: store, controller: controller)
        defer { rig.close() }
        rig.model.highlightedID = other
        XCTAssertTrue(try rig.pressReturn())
        XCTAssertEqual(rig.opened, [other])
    }

    // MARK: Thumbnails

    func testAThumbnailIsDrawnOncePerRevisionAndAppearance() throws {
        let cache = NoteThumbnailCache()
        let id = UUID()
        let content = NoteThumbnailContent(title: "Launch plan", text: "Kyoto offsite agenda and more", hasImages: true)
        let key = NoteThumbnailCache.Key(content: content, dark: false, scale: 2)
        XCTAssertNil(cache.cached(id, key: key), "a body only looks up")
        let image = try XCTUnwrap(cache.image(id, key: key))
        let m = NoteThumbnailMetrics.self
        XCTAssertEqual(image.width, Int((m.size.width + 2 * m.margin) * 2))
        XCTAssertEqual(image.height, Int((m.size.height + 2 * m.margin) * 2))
        XCTAssertEqual(cache.renderCount, 1)
        cache.image(id, key: key)
        XCTAssertNotNil(cache.cached(id, key: key))
        XCTAssertEqual(cache.renderCount, 1, "the same revision is never drawn again")

        let edited = NoteThumbnailCache.Key(content: NoteThumbnailContent(title: "Launch plan", text: "Changed", hasImages: true),
                                            dark: false, scale: 2)
        XCTAssertNil(cache.cached(id, key: edited))
        cache.image(id, key: edited)
        cache.image(id, key: NoteThumbnailCache.Key(content: edited.content, dark: true, scale: 2))
        XCTAssertEqual(cache.renderCount, 3)

        cache.keep(only: [])
        XCTAssertNil(cache.cached(id, key: edited), "a gone note's thumbnail goes")
    }

    func testSW01EvictingOneThumbnailKeepsTheRestOfTheCache() throws {
        let cache = NoteThumbnailCache()
        let key = NoteThumbnailCache.Key(content: NoteThumbnailContent(title: "A", text: "B", hasImages: false), dark: false, scale: 1)
        let ids = (0...NoteThumbnailCache.limit).map { _ in UUID() }
        for id in ids { XCTAssertNotNil(cache.image(id, key: key)) }
        XCTAssertNil(cache.cached(ids[0], key: key), "The oldest entry may be evicted")
        XCTAssertNotNil(cache.cached(ids[1], key: key), "Inserting one entry must not evict every cached image")
        XCTAssertNotNil(cache.cached(ids[NoteThumbnailCache.limit], key: key))
    }

    // MARK: Geometry

    func testARowIsTheDesignsHeightWithItsThumbnailAndTwoLines() throws {
        let id = try create("Launch plan", "Kyoto offsite agenda", tags: ["launch"])
        let model = library()
        let row = try XCTUnwrap(model.groups(store: store, drafts: []).flatMap(\.rows).first { $0.id == id })
        let view = NotesLibraryRow(details: model.libraryRow(row, store: store), thumbnails: model.thumbnails,
                                   commands: { [] }, anchors: AtticNoteRowAnchors(), onShowActions: {}, onOpen: {})
            .frame(width: 300)
            .atticDesign(.default)
        let hosting = NSHostingView(rootView: view)
        // 12 px padding, the 60 px thumbnail, 12 px: 84 px.
        XCTAssertEqual(NotesLibraryRowMetrics.height, 42)
        XCTAssertEqual(hosting.fittingSize.height, 42, accuracy: 0.5)
    }
}
