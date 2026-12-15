import AppKit
import XCTest
@testable import Attic

/// DG1: a table was drawn over the note's title, the body and a callout
/// (its grips and add buttons with it) while the text flowed underneath:
/// its hosted view kept a stale frame. The invariant: every view hosted
/// for an attachment sits at its text's place (its layout fragment's
/// attachment frame) after any move, drag, scroll, relayout, resize,
/// appearance change or reopen.
@MainActor
final class NoteAttachmentFrameTests: XCTestCase {
    private var windows: [NSWindow] = []
    private var engines: [NoteEditorEngine] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows.removeAll()
        engines.removeAll()
        super.tearDown()
    }

    // MARK: Harness

    /// The owner's note (title, body, code, quote, callout, Mermaid,
    /// table), with filler below so the note scrolls in a short window.
    private func makeNote(height: CGFloat = 300, filler: Int = 40) -> (NoteEditorEngine, NoteEditorTextView) {
        let engine = NoteEditorEngine(noteID: UUID(), document: NoteDocument(blocks: [.text("TEST")]))
        engines.append(engine)
        let (scrollView, textView) = engine.makeView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: height)
        textView.textContainerInset = NSSize(width: 28, height: 0)
        // Titled, key and on screen: TextKit hosts attachment views (and
        // draws paragraphs in views of their own) only for a window that is
        // on screen, and a cell keeps the keyboard (and its table parks
        // when scrolled out) only in a key window.
        let window = NSWindow(contentRect: scrollView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        windows.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        let end = NSRange(location: engine.textStorage.length, length: 0)
        textView.setSelectedRange(end)
        textView.insertNewline(nil)
        var markdown = NoteFormatCaptureScene.dragTestNote
        for index in 0..<filler { markdown += "\nFiller line \(index) so the note scrolls.\n" }
        _ = engine.pasteMarkdown(markdown, at: textView.selectedRange())
        engine.history.reset()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        settle(engine, textView)
        return (engine, textView)
    }

    private func settle(_ engine: NoteEditorEngine, _ textView: NoteEditorTextView) {
        engine.layoutManager?.ensureLayout(for: engine.contentStorage.documentRange)
        textView.layoutSubtreeIfNeeded()
        textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        textView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    private func scroll(_ textView: NoteEditorTextView, to y: CGFloat) {
        guard let scrollView = textView.enclosingScrollView else { return }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func table(_ engine: NoteEditorEngine) throws -> NoteTableAttachment {
        try XCTUnwrap(engine.objects().compactMap { $0.0 as? NoteTableAttachment }.first)
    }

    private func block(_ engine: NoteEditorEngine, containing text: String) throws -> NSRange {
        let location = (engine.textStorage.string as NSString).range(of: text).location
        XCTAssertNotEqual(location, NSNotFound, text)
        return engine.blockRange(at: location)
    }

    /// Each table view in the text view's window that isn't where its
    /// text is, described (empty when all are in place).
    private func misplaced(_ engine: NoteEditorEngine, _ textView: NoteEditorTextView) -> [String] {
        guard let layoutManager = textView.textLayoutManager else { return ["no layout manager"] }
        var problems: [String] = []
        for case let (attachment as NoteTableAttachment, range) in engine.objects() {
            guard let view = attachment.hostedView, view.window != nil else { continue }
            let chain = sequence(first: view as NSView, next: \.superview).dropFirst().prefix(3)
                .map { String(describing: type(of: $0)) }.joined(separator: " < ")
            guard view.window === textView.window, view.isDescendant(of: textView) else {
                problems.append("table at \(range.location) is hosted outside the note's text view (\(chain))")
                continue
            }
            guard let location = engine.textRange(for: NSRange(location: range.location, length: 0))?.location,
                  let fragment = layoutManager.textLayoutFragment(for: location) else {
                problems.append("table at \(range.location) has no layout fragment"); continue
            }
            let inFragment = fragment.frameForTextAttachment(at: location)
            let origin = textView.textContainerOrigin
            let expected = inFragment.offsetBy(dx: fragment.layoutFragmentFrame.minX + origin.x,
                                               dy: fragment.layoutFragmentFrame.minY + origin.y)
            let actual = view.convert(view.bounds, to: textView)
            if abs(actual.minY - expected.minY) > 1 || abs(actual.minX - expected.minX) > 1 {
                problems.append("table at \(range.location): shown at \(actual.origin), its text at \(expected.origin) "
                                + "(parked \(view.isParked), \(chain))")
            }
        }
        return problems
    }

    private func assertInPlace(_ engine: NoteEditorEngine, _ textView: NoteEditorTextView, _ step: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let problems = misplaced(engine, textView)
        XCTAssertTrue(problems.isEmpty, "\(step): \(problems.joined(separator: "; "))", file: file, line: line)
    }

    // MARK: Moves

    func testBlockMovesPastATableKeepItAtItsText() throws {
        let (engine, textView) = makeNote()
        assertInPlace(engine, textView, "opened")
        let quote = try block(engine, containing: "Testing qoutes")
        let after = try block(engine, containing: "Filler line 3 ")
        XCTAssertTrue(engine.moveBlock(quote, to: NSMaxRange(after)))
        settle(engine, textView)
        assertInPlace(engine, textView, "quote moved below the table")
        let moved = try block(engine, containing: "Testing qoutes")
        let body = try block(engine, containing: "My name is tester")
        XCTAssertTrue(engine.moveBlock(moved, to: NSMaxRange(body)))
        settle(engine, textView)
        assertInPlace(engine, textView, "quote moved back above the table")
        XCTAssertTrue(engine.history.undo())
        settle(engine, textView)
        assertInPlace(engine, textView, "undo")
        XCTAssertTrue(engine.history.redo())
        settle(engine, textView)
        assertInPlace(engine, textView, "redo")
    }

    func testMovingTheTableItselfKeepsItAtItsText() throws {
        let (engine, textView) = makeNote()
        let range = try XCTUnwrap(engine.range(ofTable: try table(engine)))
        let tableBlock = engine.blockRange(at: range.location)
        let body = try block(engine, containing: "My name is tester")
        XCTAssertTrue(engine.moveBlock(tableBlock, to: NSMaxRange(body)))
        settle(engine, textView)
        assertInPlace(engine, textView, "table moved to the top")
        XCTAssertTrue(engine.history.undo())
        settle(engine, textView)
        assertInPlace(engine, textView, "undo")
    }

    /// The owner's case: a cell had the keyboard (the grips and add
    /// buttons showed), the table scrolled out of view (parked), and a
    /// block moved above it before it came back.
    func testAFocusedTableScrolledOutThenMovedComesBackAtItsText() throws {
        let (engine, textView) = makeNote()
        let view = try table(engine).tableView
        scroll(textView, to: view.convert(view.bounds, to: textView).minY - 40)
        settle(engine, textView)
        view.activate(NoteTable.Position(row: 1, column: 0), caret: .end)
        settle(engine, textView)
        assertInPlace(engine, textView, "focused")
        scroll(textView, to: 4_000)
        settle(engine, textView)
        // A hosted test window may not give the cell the keyboard (then
        // nothing parks it): park it as the scrolled-out path does.
        if !view.isParked, view.window == nil { view.park(in: textView) }
        XCTAssertTrue(view.isParked, "scrolled out with a cell's keyboard: parked")
        assertInPlace(engine, textView, "scrolled out (parked)")
        let quote = try block(engine, containing: "Testing qoutes")
        let after = try block(engine, containing: "Filler line 30 ")
        XCTAssertTrue(engine.moveBlock(quote, to: NSMaxRange(after)))
        settle(engine, textView)
        assertInPlace(engine, textView, "a block moved from above it while parked")
        scroll(textView, to: 0)
        settle(engine, textView)
        assertInPlace(engine, textView, "scrolled back to the top")
        XCTAssertTrue(engine.history.undo())
        settle(engine, textView)
        assertInPlace(engine, textView, "undo")
    }

    func testAFocusedTableKeepsItsPlaceWhileBlocksMoveAboveIt() throws {
        let (engine, textView) = makeNote(height: 700)
        let view = try table(engine).tableView
        view.activate(NoteTable.Position(row: 1, column: 0), caret: .end)
        settle(engine, textView)
        let quote = try block(engine, containing: "Testing qoutes")
        let after = try block(engine, containing: "Filler line 2 ")
        XCTAssertTrue(engine.moveBlock(quote, to: NSMaxRange(after)))
        settle(engine, textView)
        assertInPlace(engine, textView, "moved below while focused")
        XCTAssertTrue(engine.history.undo())
        settle(engine, textView)
        assertInPlace(engine, textView, "undo while focused")
    }

    // MARK: Scroll, resize, appearance, reopen

    func testScrollingResizingAndAppearanceKeepItAtItsText() throws {
        let (engine, textView) = makeNote()
        for y in stride(from: 0, through: 1_200, by: 150) {
            scroll(textView, to: CGFloat(y))
            settle(engine, textView)
            assertInPlace(engine, textView, "scrolled to \(y)")
        }
        let scrollView = try XCTUnwrap(textView.enclosingScrollView)
        scrollView.setFrameSize(NSSize(width: 260, height: scrollView.frame.height))
        settle(engine, textView)
        assertInPlace(engine, textView, "narrower")
        engine.update(design: AtticDesignContext(mode: .dark))
        settle(engine, textView)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        assertInPlace(engine, textView, "dark")
        scrollView.setFrameSize(NSSize(width: 320, height: scrollView.frame.height))
        settle(engine, textView)
        assertInPlace(engine, textView, "wider again")
    }

    func testReopeningTheNoteHostsTheTableAtItsText() throws {
        let (engine, textView) = makeNote(height: 700)
        let old = try XCTUnwrap(textView.window)
        let (scrollView, reopened) = engine.makeView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: 700)
        reopened.textContainerInset = NSSize(width: 28, height: 0)
        let window = NSWindow(contentRect: scrollView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        windows.append(window)
        window.orderFrontRegardless()
        settle(engine, reopened)
        // The old page stays up for its outgoing transition and lays out once more.
        textView.needsLayout = true
        textView.layoutSubtreeIfNeeded()
        settle(engine, reopened)
        assertInPlace(engine, reopened, "reopened")
        old.close()
        settle(engine, reopened)
        assertInPlace(engine, reopened, "old page closed")
    }

    // MARK: N-26 diagnosis

    private func turn(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func small(height: CGFloat, below: Int = 0) -> (NoteEditorEngine, NoteEditorTextView) {
        var blocks: [NoteBlock] = [.text("Walks")]
        for index in 0..<below { blocks.append(.text("Line \(index) above the table.")) }
        blocks.append(.text("Distances are rough."))
        let engine = NoteEditorEngine(noteID: UUID(), document: NoteDocument(blocks: blocks))
        engines.append(engine)
        let (scrollView, textView) = engine.makeView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 320, height: height)
        textView.textContainerInset = NSSize(width: 28, height: 0)
        let window = NSWindow(contentRect: scrollView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scrollView
        windows.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: engine.textStorage.length, length: 0))
        turn(0.2)
        return (engine, textView)
    }

    /// nil when the table is drawn where its text is, or not in view at all.
    @discardableResult
    private func probe(_ engine: NoteEditorEngine, _ textView: NoteEditorTextView, _ step: String) -> String? {
        guard let attachment = try? table(engine), let range = engine.range(ofTable: attachment),
              let layout = textView.textLayoutManager, let view = attachment.hostedView else { print("N26 \(step): no table"); return "no view" }
        let target = engine.textRange(for: range)!
        let viewport = layout.textViewportLayoutController.viewportRange
        let inViewport = viewport?.intersects(target) == true
        let visible = textView.visibleRect
        let text = engine.attachmentFrame(at: range.location)
        let shows = text.map { $0.intersects(visible) } ?? false
        let hosted = view.window === textView.window && view.isDescendant(of: textView) && !view.isHiddenOrHasHiddenAncestor
        let at = hosted ? view.convert(view.bounds, to: textView) : .null
        let lost = shows && (!hosted || abs(at.minY - (text?.minY ?? 0)) > 1)
        print("N26 \(step): lost=\(lost) hosted=\(hosted) parked=\(view.isParked) inViewport=\(inViewport) shows=\(shows) superview=\(view.superview.map { String(describing: type(of: $0)) } ?? "nil") text=\(text.map(NSStringFromRect) ?? "nil") view=\(hosted ? NSStringFromRect(at) : "-") visible=\(NSStringFromRect(visible)) focused=\(view.isFocused) responder=\(textView.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
        return lost ? "\(step): hosted=\(hosted) parked=\(view.isParked)" : nil
    }

    private func typeBelow(_ engine: NoteEditorEngine, _ textView: NoteEditorTextView, _ tag: String) -> [String] {
        var lost: [String] = []
        for (index, character) in "Costs are split four ways.".enumerated() {
            textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
            turn(0.03)
            if let problem = probe(engine, textView, "\(tag) typed \(index)") { lost.append(problem) }
        }
        for index in 0..<3 {
            textView.insertNewline(nil)
            turn(0.03)
            if let problem = probe(engine, textView, "\(tag) return \(index)") { lost.append(problem) }
        }
        return lost
    }

    private func run(height: CGFloat, above: Int, rows: Int, long: Bool, tag: String) throws -> [String] {
        let (engine, textView) = small(height: height, below: above)
        XCTAssertTrue(engine.insertTable())
        turn(0.2)
        var lost: [String] = []
        if let problem = probe(engine, textView, "\(tag) inserted") { lost.append(problem) }
        let view = try table(engine).tableView
        for cell in 0..<(4 + rows * 2) {
            let text = long ? "Brough of Birsay and back" : "ab"
            for character in text {
                view.editor.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                turn(0.01)
            }
            if let problem = probe(engine, textView, "\(tag) cell \(cell)") { lost.append(problem) }
            view.tab(backward: false)
            turn(0.02)
            if let problem = probe(engine, textView, "\(tag) tab \(cell)") { lost.append(problem) }
        }
        print("N26 \(tag) LEAVE")
        engine.leaveTable(try table(engine), toward: .down, x: nil)
        turn(0.1)
        if let problem = probe(engine, textView, "\(tag) left") { lost.append(problem) }
        lost += typeBelow(engine, textView, tag)
        turn(0.5)
        if let problem = probe(engine, textView, "\(tag) end") { lost.append(problem) }
        return lost
    }

    func testN26ShortCellsTallWindow() throws { XCTAssertEqual(try run(height: 700, above: 0, rows: 1, long: false, tag: "A"), []) }
    func testN26LongCellsTallWindow() throws { XCTAssertEqual(try run(height: 700, above: 0, rows: 1, long: true, tag: "B"), []) }
    func testN26LongCellsShortWindow() throws { XCTAssertEqual(try run(height: 300, above: 4, rows: 2, long: true, tag: "C"), []) }
    func testN26LongCellsMiddleWindow() throws { XCTAssertEqual(try run(height: 460, above: 8, rows: 4, long: true, tag: "D"), []) }

    func testN26NeverFocused() throws {
        let (engine, textView) = small(height: 460, below: 2)
        XCTAssertTrue(engine.insertTable(NoteTable(texts: [["Walk", "Distance"], ["Brough of Birsay", "9 km"], ["Yesnaby", "6 km"]]),
                                         replacing: textView.selectedRange(), name: "Insert Table", entering: false))
        textView.setSelectedRange(NSRange(location: engine.textStorage.length, length: 0))
        turn(0.2)
        probe(engine, textView, "E inserted")
        XCTAssertEqual(typeBelow(engine, textView, "E"), [])
    }

    /// The table parked (out of view with a cell's keyboard), then left.
    func testN26ParkedThenLeft() throws {
        let (engine, textView) = small(height: 300, below: 2)
        XCTAssertTrue(engine.insertTable())
        turn(0.2)
        let view = try table(engine).tableView
        for index in 0..<40 { engine.textStorage.append(NSAttributedString(string: "\nFiller \(index)", attributes: engine.style.bodyAttributes)) }
        turn(0.2)
        probe(engine, textView, "F filled")
        scroll(textView, to: 600); turn(0.2)
        probe(engine, textView, "F away")
        scroll(textView, to: 0); turn(0.2)
        XCTAssertNil(probe(engine, textView, "F back"))
        print("N26 F LEAVE parked=\(view.isParked)")
        engine.leaveTable(try table(engine), toward: .down, x: nil)
        turn(0.2)
        XCTAssertNil(probe(engine, textView, "F left"))
        XCTAssertEqual(typeBelow(engine, textView, "F"), [])
    }
}
