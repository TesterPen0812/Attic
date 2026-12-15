import AppKit
import SwiftUI

// MARK: - Actions

/// Everything a task row or card can do, and so what it offers: one
/// definition read by the keys (`AtticTaskKeys`), the buttons, VoiceOver
/// (`accessibilityActions(for:)`) and the page's right-click menu. A
/// command a row cannot perform is nil and is offered nowhere (a Done log
/// row cannot start working, move or be deleted). Phase 1 passes the
/// store's operations, the gallery records which one fired.
struct AtticTaskActions {
    /// The circle's click, Space (and ⌥Space): done, or a done task back to
    /// what it was (Direction A: one-click completion).
    let toggleDone: () -> Void
    /// ⇧Space, the right-click menu and VoiceOver: start or stop working
    /// on the task (the circle's centre dot).
    var toggleWorking: (() -> Void)?
    /// A click on the row, ⌘Return and VoiceOver "Open page" (named by
    /// `names.openPage`).
    let openPage: () -> Void
    /// ⌘B and VoiceOver "Move to Backlog" (or "Move to Now" on Later).
    var moveToBacklog: (() -> Void)?
    /// Delete and VoiceOver "Delete".
    var delete: (() -> Void)?
    /// Return on a focused row in a list, and VoiceOver "Edit title": edit
    /// the title in place (nil where the title cannot be edited).
    var editTitle: (() -> Void)? = nil
    /// The Done page's "Restore to Now" (to Now as to do, whatever the task
    /// was before), where it is offered.
    var restoreToNow: (() -> Void)? = nil
    /// ⌘↑ ⌘↓ and VoiceOver "Move up" / "Move down" (round 10): one place
    /// within the task's group.
    var moveUp: (() -> Void)? = nil
    var moveDown: (() -> Void)? = nil
    /// VoiceOver "Add subtask" (round 10).
    var addSubtask: (() -> Void)? = nil
    /// ⌘C and ⌘D, and their VoiceOver actions (round 10).
    var copy: (() -> Void)? = nil
    var duplicate: (() -> Void)? = nil
    /// VoiceOver "Change priority" (round 10): the priority choices.
    var changePriority: (() -> Void)? = nil
    /// ⇧⌘I, the row's actions button and VoiceOver "Show actions" (round
    /// 10): the task's whole menu, with every command's shortcut.
    var showActions: (() -> Void)? = nil
    /// What the commands are called where they differ from the defaults.
    var names = Names()

    struct Names {
        /// ⌘Return's command as VoiceOver says it: "Open page", or the
        /// Phase 1 labels' "Open files" / "Show details" / "Close details".
        var openPage = String(localized: "Open page")
    }

    /// The VoiceOver actions a task offers, named for its state: Complete
    /// (or Mark as not done), Start working (or Stop working), Restore to
    /// Now, Open page, Edit title, Move to Backlog, Delete; only those it can
    /// perform.
    func accessibilityActions(for state: AtticTaskState) -> [(name: String, handler: () -> Void)] {
        var list: [(name: String, handler: () -> Void)] = [
            (state == .done ? String(localized: "Mark as not done") : String(localized: "Complete"), toggleDone)
        ]
        if let toggleWorking {
            list.append((state == .inProgress ? String(localized: "Stop working") : String(localized: "Start working"), toggleWorking))
        }
        if let restoreToNow { list.append((String(localized: "Restore to Now"), restoreToNow)) }
        list.append((names.openPage, openPage))
        if let editTitle { list.append((String(localized: "Edit title"), editTitle)) }
        if let moveToBacklog {
            list.append((state == .backlog ? String(localized: "Move to Now") : String(localized: "Move to Backlog"), moveToBacklog))
        }
        if let changePriority { list.append((String(localized: "Change priority"), changePriority)) }
        if let addSubtask { list.append((String(localized: "Add subtask"), addSubtask)) }
        if let moveUp { list.append((String(localized: "Move up"), moveUp)) }
        if let moveDown { list.append((String(localized: "Move down"), moveDown)) }
        if let copy { list.append((String(localized: "Copy"), copy)) }
        if let duplicate { list.append((String(localized: "Duplicate"), duplicate)) }
        if let showActions { list.append((String(localized: "Show actions"), showActions)) }
        if let delete { list.append((String(localized: "Delete"), delete)) }
        return list
    }
}

/// The task commands' keys, defined once (round 10): the keys answer them
/// (`AtticTaskKeys`, the page's list keys), and every menu that offers a
/// command shows its key from here. Checked against the spec's key map:
/// ⌘C, ⌘D (Canvas's duplicate, the same meaning) and ⇧⌘I take nothing
/// else on the Tasks page or in the shell.
enum AtticTaskShortcut {
    static let complete = KeyboardShortcut(.space, modifiers: [])
    static let working = KeyboardShortcut(.space, modifiers: .shift)
    static let editTitle = KeyboardShortcut(.return, modifiers: [])
    static let openPage = KeyboardShortcut(.return, modifiers: .command)
    static let later = KeyboardShortcut("b", modifiers: .command)
    static let delete = KeyboardShortcut(.delete, modifiers: [])
    static let moveUp = KeyboardShortcut(.upArrow, modifiers: .command)
    static let moveDown = KeyboardShortcut(.downArrow, modifiers: .command)
    static let copy = KeyboardShortcut("c", modifiers: .command)
    static let duplicate = KeyboardShortcut("d", modifiers: .command)
    /// ⇧⌘I opens the selected task's page (Accepted 2026-10-30, "Tasks:
    /// going into a task's page"); a task's actions stay on right-click and
    /// •••. A subtask line, which has no page, keeps it for its menu.
    static let page = KeyboardShortcut("i", modifiers: [.command, .shift])
    /// Priority (follow-up part 2): ⌥⌘0 No Priority, ⌥⌘1 Low, ⌥⌘2 Medium,
    /// ⌥⌘3 High.
    static let priorityNone = KeyboardShortcut("0", modifiers: [.command, .option])
    static let priorityLow = KeyboardShortcut("1", modifiers: [.command, .option])
    static let priorityMedium = KeyboardShortcut("2", modifiers: [.command, .option])
    static let priorityHigh = KeyboardShortcut("3", modifiers: [.command, .option])
    static let priorities = [priorityNone, priorityLow, priorityMedium, priorityHigh]
    /// ⌥⌘T opens the tag bar on its first tag, and closes it (Accepted
    /// 2026-11-13, "Tag bar collapsed, several tags, status filters"), on
    /// Tasks and in Notes' All notes (`PanelTagBarKeys`).
    static let tagBar = KeyboardShortcut("t", modifiers: [.command, .option])

    /// The number row's key codes (ANSI), 0 to 9.
    private static let digitKeyCodes: [Int: UInt16] = [0: 29, 1: 18, 2: 19, 3: 20, 4: 21, 5: 23, 6: 22, 7: 26, 8: 28, 9: 25]

    /// Whether a key press is `shortcut` (letters by their character, so
    /// any layout's C is ⌘C).
    static func matches(_ shortcut: KeyboardShortcut, characters: String?, keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let relevant = modifiers.intersection([.command, .shift, .option, .control])
        guard relevant == AtticNativeMenu.modifiers(shortcut.modifiers) else { return false }
        switch shortcut.key {
        case .upArrow: return keyCode == 126
        case .downArrow: return keyCode == 125
        case .return: return keyCode == 36 || keyCode == 76
        case .delete: return keyCode == 51
        case .space: return keyCode == 49
        default:
            // The digits by their key too: ⌥ changes what a digit types on
            // some layouts, and the number row's keys are the same keys.
            if let digit = shortcut.key.character.wholeNumberValue, let code = digitKeyCodes[digit], keyCode == code { return true }
            return characters?.lowercased() == String(shortcut.key.character)
        }
    }
}

/// Whether a text field is typing (round 5, the owner's blocker: Backspace
/// in the tag picker's field deleted the task). SwiftUI offers a key to the
/// focused view's ancestors before the field sees it, and a popover's field
/// is a descendant of the row that opened it, so without this a row or the
/// page could take Delete, Space, Return, ⌘B, arrows or ⌘Z from a field.
/// While an editable text view (a field's editor, the add bar, a title or
/// subtask editor, the Done search, a picker's search) has the keyboard in
/// the key window, no page or row command answers a key: the field does.
/// The same holds while an Attic pop-over (`atticPopover`) is open, a
/// field or not, key or not: the date picker's Space or Backspace is never
/// the row's Complete or Delete (round 5: the class of the owner's blocker).
enum AtticTextInput {
    /// An editable text view is the key window's first responder, or an
    /// Attic pop-over is open.
    @MainActor static var hasKeyboard: Bool {
        isTyping(NSApp.keyWindow?.firstResponder) || isPopoverOpen
    }

    /// An Attic pop-over is on screen: its keys are its own, whichever
    /// window AppKit delivers them to.
    @MainActor static var isPopoverOpen: Bool {
        AtticDropdownPresenter.isAnyOpen || popoverWindows.allObjects.contains { $0.isVisible }
    }

    static func isTyping(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextView)?.isEditable == true
    }

    /// The windows of the pop-overs Attic shows (weak: a closed pop-over's
    /// window goes).
    @MainActor private static let popoverWindows = NSHashTable<NSWindow>.weakObjects()

    /// `window` shows an Attic pop-over's content: its keys are its own.
    @MainActor static func isPopover(_ window: NSWindow) -> Bool {
        popoverWindows.contains(window)
    }

    @MainActor static func notePopover(_ window: NSWindow) {
        popoverWindows.add(window)
    }

    /// A command reached by a key (a menu's key equivalent included) while
    /// a field has the keyboard: it belongs to the field, not the command.
    ///
    /// A command the person chose in an open menu is not such a key, even
    /// when the event current while it runs is a key down (Return or
    /// Space choosing the highlighted item, or the key that opened the
    /// menu) and an editable text view is first responder somewhere: on
    /// macOS 27 a context menu carries its own text field (Ask Siri), and
    /// the composer can stay first responder under a menu. Only the
    /// command's own key equivalent can still belong to a typing field
    /// (PR prep, P2: the menus' Open Files… did nothing on the owner's Mac
    /// while ⌘Return worked).
    @MainActor static var ownsCurrentKey: Bool {
        owns(NSApp.currentEvent, menuChoice: menuChoice, hasKeyboard: { hasKeyboard })
    }

    /// What a menu item the person chose is running: its key equivalent
    /// (`.some(nil)` for an item without one). Nil outside a menu choice.
    @MainActor private(set) static var menuChoice: KeyboardShortcut?? = nil

    /// Runs a menu item's command as a choice made in its menu
    /// (`AtticMenuItems`, `AtticNativeMenu`).
    @MainActor static func choosing(_ keyEquivalent: KeyboardShortcut?, _ action: () -> Void) {
        let outer = menuChoice
        menuChoice = .some(keyEquivalent)
        defer { menuChoice = outer }
        action()
    }

    /// Runs a key's command that a typing field passed on to the selection
    /// (`TasksPage.typingFieldPasses`): as a menu choice without a key
    /// equivalent, the key is not the field's while it runs.
    @MainActor static func passingToSelection(_ action: () -> Void) {
        choosing(nil, action)
    }

    /// The rule, without AppKit state (tests): a key down while a field
    /// has the keyboard belongs to the field, unless a menu choice is
    /// running and the key is not that item's own key equivalent.
    static func owns(_ event: NSEvent?, menuChoice: KeyboardShortcut??, hasKeyboard: () -> Bool) -> Bool {
        guard let event, event.type == .keyDown else { return false }
        if case .some(let keyEquivalent) = menuChoice {
            guard let keyEquivalent,
                  AtticTaskShortcut.matches(keyEquivalent, characters: event.charactersIgnoringModifiers,
                                            keyCode: event.keyCode, modifiers: event.modifierFlags) else { return false }
        }
        return hasKeyboard()
    }
}

/// The task keys a focused row or card answers (spec § Keyboard map, as
/// Direction A changes it): Space (and ⌥Space) completes or un-completes,
/// ⇧Space starts or stops working, ⌘Return opens the page; rows also take
/// ⌘B (Later) and Delete. ↑ ↓ and ⌘↑ ⌘↓ belong to the list, and Return
/// (edit title) to the row's title editor.
enum AtticTaskKeys {
    enum Command: Equatable { case toggleDone, toggleWorking, openPage, moveToBacklog, delete, editTitle, copy, duplicate, showActions }

    /// The command for a key, or nil when the key is not a task key.
    static func command(key: KeyEquivalent, characters: String, modifiers: EventModifiers, listCommands: Bool) -> Command? {
        let relevant = modifiers.intersection([.command, .option, .control, .shift])
        // ⌥Space types a non-breaking space, so match the characters too.
        if key == .space || characters == " " || characters == "\u{A0}" {
            if relevant == [] || relevant == .option { return .toggleDone }
            if relevant == .shift { return .toggleWorking }
            return nil
        }
        if key == .return, relevant == .command { return .openPage }
        guard listCommands else { return nil }
        // Return edits the title. The row answers it itself: left to the
        // list, a focused row would take Return as a click.
        if key == .return, relevant == [] { return .editTitle }
        // Backspace arrives as U+007F (or U+0008), forward delete as U+F728.
        let deletes: Set<Character> = [KeyEquivalent.delete.character, KeyEquivalent.deleteForward.character, "\u{7F}", "\u{8}", "\u{F728}"]
        if deletes.contains(key.character) || characters.first.map(deletes.contains) == true, relevant == [] { return .delete }
        if relevant == .command, key.character == "b" || characters.lowercased() == "b" { return .moveToBacklog }
        // Round 10: copy, duplicate and the actions menu.
        if relevant == .command, key.character == "c" || characters.lowercased() == "c" { return .copy }
        if relevant == .command, key.character == "d" || characters.lowercased() == "d" { return .duplicate }
        if isShiftCommandI(key: key, characters: characters, modifiers: modifiers) { return .openPage }
        return nil
    }

    /// ⇧⌘I (`AtticTaskShortcut.page`).
    static func isShiftCommandI(key: KeyEquivalent, characters: String, modifiers: EventModifiers) -> Bool {
        modifiers.intersection([.command, .option, .control, .shift]) == [.command, .shift]
            && (key.character.lowercased() == "i" || characters.lowercased() == "i")
    }

    /// Whether `actions` offer the command (a key for a command the task
    /// does not offer goes on to whatever else answers it).
    static func offers(_ command: Command, _ actions: AtticTaskActions) -> Bool {
        switch command {
        case .toggleDone, .openPage: true
        case .toggleWorking: actions.toggleWorking != nil
        case .moveToBacklog: actions.moveToBacklog != nil
        case .delete: actions.delete != nil
        case .editTitle: actions.editTitle != nil
        case .copy: actions.copy != nil
        case .duplicate: actions.duplicate != nil
        case .showActions: actions.showActions != nil
        }
    }

    static func perform(_ command: Command, _ actions: AtticTaskActions) {
        switch command {
        case .toggleDone: actions.toggleDone()
        case .toggleWorking: actions.toggleWorking?()
        case .openPage: actions.openPage()
        case .moveToBacklog: actions.moveToBacklog?()
        case .delete: actions.delete?()
        case .editTitle: actions.editTitle?()
        case .copy: actions.copy?()
        case .duplicate: actions.duplicate?()
        case .showActions: actions.showActions?()
        }
    }
}

private extension View {
    /// Keyboard focus for a task row or card: focusable, the system focus
    /// effect replaced by Attic's 2 pt ring (drawn by the caller from
    /// `isFocused`), and the task keys. Captures (`ImageRenderer`) have no
    /// focus system, so they get none of it.
    @ViewBuilder
    func atticTaskFocus(_ isFocused: Binding<Bool>, enabled: Bool, actions: AtticTaskActions, listCommands: Bool, live: Bool,
                        external: AtticRowFocus? = nil, answersKeys: Bool = true) -> some View {
        if live, let external {
            modifier(AtticListTaskFocusModifier(enabled: enabled, answersKeys: answersKeys, actions: actions,
                                                listCommands: listCommands, focus: external))
        } else if live {
            modifier(AtticTaskFocusModifier(isFocused: isFocused, enabled: enabled && answersKeys, actions: actions, listCommands: listCommands))
        } else {
            self
        }
    }

    /// The task's VoiceOver actions.
    func atticTaskAccessibilityActions(_ actions: AtticTaskActions, state: AtticTaskState) -> some View {
        accessibilityActions {
            ForEach(Array(actions.accessibilityActions(for: state).enumerated()), id: \.offset) { _, action in
                Button(action.name, action: action.handler)
            }
        }
    }
}

/// The live focus machinery for a task row or card. It owns the
/// `FocusState` and mirrors it into the component's own state, so the
/// component never touches `FocusState` (captures have no focus system).
private struct AtticTaskFocusModifier: ViewModifier {
    @Binding var isFocused: Bool
    let enabled: Bool
    let actions: AtticTaskActions
    let listCommands: Bool

    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable(enabled)
            .focused($focused)
            .focusEffectDisabled()
            .onChange(of: focused) { _, now in isFocused = now }
            .onKeyPress(phases: .down) { press in
                guard enabled, !AtticTextInput.hasKeyboard, let command = AtticTaskKeys.command(
                    key: press.key, characters: press.characters, modifiers: press.modifiers, listCommands: listCommands
                ), AtticTaskKeys.offers(command, actions) else { return .ignored }
                AtticTaskKeys.perform(command, actions)
                return .handled
            }
    }
}

/// A row's place in a list's keyboard focus (round 12): the page that draws
/// it and its task. One task can be drawn by two pages (Now's "Completed
/// today" and Done both draw a finished task), so the task's id alone is not
/// one row.
struct AtticRowFocusID: Hashable {
    let page: Int
    let id: UUID
}

/// A list's keyboard focus for one of its rows: the list owns one
/// `FocusState<AtticRowFocusID?>` for all its rows, so ↑ ↓ and a click can
/// move focus from row to row (Phase 1).
struct AtticRowFocus {
    /// The list's focus state, for a list whose rows take focus (the
    /// Calendar agenda). nil for a list that owns the keyboard itself (the
    /// Tasks list, list-owned-focus.md §2.1): its rows are not focusable
    /// and answer no key; the list's own handler acts on its cursor row.
    let binding: FocusState<AtticRowFocusID?>.Binding?
    let id: AtticRowFocusID
    /// Read when the list builds the row, as a value: the row redraws its
    /// ring the moment focus moves (a binding alone let it lag a row
    /// behind, the computer-use review's bug 4).
    let isFocused: Bool
    /// Whether the row's page is the one that answers the keyboard (round
    /// 12): a page kept built beside it draws its rows but takes no focus
    /// and answers no key. A closure, read when a key arrives: a page shown
    /// by a tab click keeps the rows it built while hidden (the row is not
    /// redrawn for the change, round 11), so a value read at build time
    /// would leave them deaf.
    let isActive: () -> Bool

    /// With the list's own record of which row has the keyboard: a lazy
    /// list's cell that reads the focus state reads it as it was when the
    /// list was built (the Tasks page, deep review P2-04), so the list
    /// keeps a copy and says whether this row has it.
    init(binding: FocusState<AtticRowFocusID?>.Binding, id: AtticRowFocusID, isFocused: Bool,
         isActive: @escaping () -> Bool = { true }) {
        self.binding = binding
        self.id = id
        self.isActive = isActive
        self.isFocused = isFocused
    }

    /// A row of a list that owns the keyboard: `isFocused` is the list's
    /// cursor while the list holds the keyboard.
    init(listOwned id: AtticRowFocusID, isFocused: Bool) {
        binding = nil
        self.id = id
        isActive = { false }
        self.isFocused = isFocused
    }
}

/// The same keys as `AtticTaskFocusModifier`, with focus held by the list.
private struct AtticListTaskFocusModifier: ViewModifier {
    let enabled: Bool
    /// Off while the row's title is edited: the row stays focusable (so
    /// its focus never jumps elsewhere as the editor appears), but the
    /// editor, not the row, takes the keys.
    let answersKeys: Bool
    let actions: AtticTaskActions
    let listCommands: Bool
    let focus: AtticRowFocus

    @ViewBuilder
    func body(content: Content) -> some View {
        if let binding = focus.binding {
            content
                .focusable(enabled)
                .focused(binding, equals: focus.id)
                .focusEffectDisabled()
                .onKeyPress(phases: .down) { press in
                    guard enabled, focus.isActive(), answersKeys, !AtticTextInput.hasKeyboard, let command = AtticTaskKeys.command(
                        key: press.key, characters: press.characters, modifiers: press.modifiers, listCommands: listCommands
                    ), AtticTaskKeys.offers(command, actions) else { return .ignored }
                    AtticTaskKeys.perform(command, actions)
                    return .handled
                }
        } else {
            // The list owns the keyboard: the row takes no focus, so a move
            // from row to row is no focus move (list-owned-focus.md §2.1).
            content.focusEffectDisabled()
        }
    }
}

/// Editing a row's title in place (Return or a double-click): Return
/// saves, Esc cancels, and leaving the field saves (nothing typed is lost).
struct AtticTitleEditing {
    var text: Binding<String>
    /// Saves; false when the save failed, so the field stays open with the
    /// text and Return can try again.
    let commit: () -> Bool
    let cancel: () -> Void
    /// Return, when it means more than saving (O17-04: a subtask's Return
    /// saves it and moves on to a new one); nil: Return saves (`commit`).
    /// Leaving the field always only saves.
    var submit: (() -> Bool)? = nil
    /// The title editor understands the add bar's shorthand (owner fix 4):
    /// what it draws as chips and what the field reports. nil keeps a
    /// plain field (the new-subtask line).
    var tokens: Tokens? = nil
    /// VoiceOver's name for the field ("Title", "New subtask of …").
    var accessibilityLabel = String(localized: "Title")
    /// Shown in the empty plain field ("Add subtask…" on the new-subtask
    /// line, round 13); nil shows nothing, as a title editor never empties.
    var placeholder: String? = nil

    /// Only subtask editors consume Backspace on a truly empty field.
    var emptyBackspace: (() -> Bool)? = nil
    var pageUndo: ((_ nativeHasUndo: Bool) -> Bool)? = nil
    var pageRedo: ((_ nativeHasRedo: Bool) -> Bool)? = nil
    var didEdit: (() -> Void)? = nil
    var admitEdit: (() -> Bool)? = nil

    struct Tokens {
        var chips: [AtticTokenChip]
        /// Backspace after a chip, edits and the caret, as in the add bar.
        let dismissChip: (NSRange) -> Void
        let edited: (NSRange, String) -> Void
        let caretMoved: (Int) -> Void
        /// The title's own undo history (text and pieces together).
        var undoDraft: (() -> (text: String, selection: NSRange)?)? = nil
        var redoDraft: (() -> (text: String, selection: NSRange)?)? = nil
        var selectionMoved: ((NSRange) -> Void)? = nil
        /// ⌘Z past the title's own history: the page's.
        var undoFallback: () -> Void = {}
        var redoFallback: () -> Void = {}
        var admitEdit: (() -> Bool)? = nil
    }
}

/// The title editor: the row's title style, in place, focused on appear.
/// With `tokens`, the add bar's native chip field (owner fix 4).
struct AtticRowTitleEditor: View {
    /// A task row's title is the panel design's 12 pt medium; subtasks keep theirs.
    var style: AtticTextStyle = .rowTitle
    let editing: AtticTitleEditing

    @Environment(\.atticDesign) private var design
    @FocusState private var focused: Bool
    @State private var tokenFocused = true
    @State private var finished = false
    /// How often the editor took the keyboard back from a loss no input
    /// caused (the list settling as the editor appears).
    @State private var reclaims = 0

    var body: some View {
        if let tokens = editing.tokens {
            AtticTokenField(
                text: editing.text,
                chips: tokens.chips,
                isFocused: $tokenFocused,
                accessibilityLabel: editing.accessibilityLabel,
                actions: AtticTokenFieldActions(
                    submit: { _ in finish(commit: true) },
                    dismissChip: tokens.dismissChip,
                    multilinePaste: { _ in false },
                    escape: { finish(commit: false); return true },
                    edited: tokens.edited,
                    caretMoved: tokens.caretMoved,
                    undoDraft: tokens.undoDraft,
                    redoDraft: tokens.redoDraft,
                    selectionMoved: tokens.selectionMoved,
                    undoFallback: tokens.undoFallback,
                    redoFallback: tokens.redoFallback,
                    admitEdit: tokens.admitEdit
                ),
                style: style,
                ink: .heading,
                // On its row (selected while edited): the row's secondary grey.
                pieceInk: .helper,
                accessibilityIdentifier: "AtticTitleField"
            )
            .frame(height: AtticTaskRowMetrics.titleLineHeight)
            .onAppear { tokenFocused = true }
            .onChange(of: tokenFocused) { _, now in lost(now) { tokenFocused = true } }
            .onChange(of: editing.text.wrappedValue) { _, _ in finished = false }
        } else if editing.emptyBackspace != nil {
            // A subtask's entry wraps and grows with its text (O17-05).
            AtticSubtaskTitleField(editing: editing, color: NSColor(design.tokens.color(.heading)))
                .frame(minHeight: AtticTaskRowMetrics.titleLineHeight)
        } else {
            TextField("", text: editing.text,
                      prompt: editing.placeholder.map { Text($0).foregroundStyle(design.tokens.color(.placeholder)) })
                .textFieldStyle(.plain)
                .font(style.font)
                .foregroundStyle(design.tokens.color(.heading))
                .focused($focused)
                .onSubmit { finish(commit: true) }
                .onExitCommand { finish(commit: false) }
                .onAppear {
                    focused = true
                    // Again once the list has settled its own focus for this
                    // change, so the field keeps the keyboard.
                    DispatchQueue.main.async { if !finished { focused = true } }
                }
                .onChange(of: focused) { _, now in lost(now) { focused = true } }
                // A field that stays for the next entry (a new subtask) is
                // ready again once its text is cleared or changed.
                .onChange(of: editing.text.wrappedValue) { _, _ in finished = false }
                .accessibilityLabel(editing.accessibilityLabel)
        }
    }

    /// The field lost the keyboard. A person's departure (a click, a key)
    /// saves; a loss no input caused is the list settling its own focus as
    /// the editor is presented, and the editor takes the keyboard back, a
    /// couple of times at most (round 4: no timing guess, and a click
    /// elsewhere is never overridden).
    private func lost(_ now: Bool, refocus: @escaping () -> Void) {
        guard !now else { return }
        if Self.isPersonsDeparture(NSApp.currentEvent?.type) || reclaims >= 2 {
            finish(commit: true)
        } else {
            reclaims += 1
            DispatchQueue.main.async { if !finished { refocus() } }
        }
    }

    /// Input a person makes to leave a field.
    static func isPersonsDeparture(_ type: NSEvent.EventType?) -> Bool {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown: true
        default: false
        }
    }

    private func finish(commit: Bool) {
        guard !finished else { return }
        if commit {
            // A failed save leaves the editor ready to try again.
            finished = editing.commit()
        } else {
            finished = true
            editing.cancel()
        }
    }
}

// MARK: - Status circle

/// The status circle shows and changes a task's state (Direction A,
/// 2026-09-26: the circle is for completion; priority is a mark after the
/// title):
///
/// - **To do:** a plain grey ring (the owner's changelog, 27 Oct: 0.8 pt),
///   whatever the priority.
/// - **In progress:** the firmer ring in the title's ink (1.2 pt).
/// - **With subtasks** (to do or in progress; the changelog's option 1c,
///   which replaced the pie and the centre dot): the ring splits into one
///   light-grey segment per subtask (1.2 pt), and finished subtasks turn
///   their segment ink, filling clockwise from the top. Above eight
///   subtasks it is one continuous arc.
/// - **Hover:** a grey check appears inside the ring, previewing the click.
/// - **Done:** a filled disc in the same ink with its tick in the inverse
///   (owner, 2026-10-10): only done is filled and ticked.
/// - **Backlog (Later):** the same ring, dashed.
///
/// Completing: the done disc sweeps in from 12 o'clock, then the check
/// draws and the haptic tick lands (springs, so a change of mind mid-way
/// reverses smoothly); Reduce Motion fades the done disc in. Disabled, the
/// ring takes the disabled icon colour (3 : 1), never faded below it.
struct AtticStatusCircle: View {
    let state: AtticTaskState
    /// Ticked and total subtasks: the segmented ring when there are any.
    var subtasks: (done: Int, total: Int)?
    /// The circle itself is hovered: a grey check previews the click.
    var showsCheckPreview = false
    /// Pin the check's drawing progress (gallery); nil animates live.
    var checkProgress: Double?
    /// Pin the completion sweep, 0 (nothing) to 1 (the full disc)
    /// (gallery); nil animates live.
    var completionProgress: Double?
    var isDisabled = false
    /// Hovered, or its row has keyboard focus: an open ring steps up from
    /// its quiet rest to a firm ring (owner fix 1 + review 12), without
    /// changing its geometry.
    var isEmphasised = false

    @Environment(\.atticDesign) private var design
    @State private var completion: Double = 1
    @State private var drawnCheck: Double = 1
    /// Counts completions: each one plays the tick's pop.
    @State private var tickTrigger = 0
    @State private var discOpacity: Double = 1
    @State private var probeID = UUID()
    @State private var checkProbeID = UUID()

    /// Phase 0's confident circles: the ring is the task title's primary
    /// ink, open or working (the working one adds its centre dot).
    static let ringInk: AtticInk = .heading
    static let activeInk: AtticInk = .heading
    /// The segmented ring's open segments: the quiet open ring's grey,
    /// lighter (v11: rgb(214,216,219) against the open ring's
    /// rgb(196,198,201) on white). See-through on glass, as the open ring is.
    static let trackShare = 0.7
    /// The hover check's weight (v11: 2.2 design px).
    static let previewCheckWidth: CGFloat = 1.1
    /// The appearance check's name for an open (to do or Later) ring.
    static let openRingProbeName = "open status ring"
    /// The tick lands on pop (Accepted 2026-11-10): it draws and grows from
    /// this scale on the feel's pop spring while the disc sweeps on
    /// `complete`, unchanged.
    static let tickStartScale: CGFloat = 0.6

    /// The tick's animation: pop (Lively 0.30 s / 0.28), or the Reduced
    /// fallback (the disc and its check fade in together).
    static func tickSpring(tuning: AtticMotionTuning = .current) -> Spring {
        Spring(duration: tuning.tick.response, bounce: tuning.tick.bounce)
    }

    static func tickAnimation(reduceMotion: Bool, tuning: AtticMotionTuning = .current) -> Animation? {
        if reduceMotion { return AtticMotionPreset.complete.animation(reduceMotion: true) }
        return .spring(duration: tuning.tick.response, bounce: tuning.tick.bounce)
    }

    var body: some View {
        let tokens = design.tokens
        let m = AtticStatusCircleMetrics.self
        let ringInk: AtticInk = isDisabled ? .disabledIcon : (state == .inProgress ? Self.activeInk : Self.ringInk)
        let colour = tokens.color(ringInk)
        // An open ring (to do, Later) is the quiet ring of owner fix 1.
        let openColour = isDisabled ? colour : tokens.openRing(emphasised: isEmphasised).color
        let openForeground = isDisabled ? tokens.ink(ringInk) : tokens.openRing(emphasised: isEmphasised)
        let width = m.ringWidth(increaseContrast: design.increaseContrast)
        let size = AtticControlSize.statusCircle
        let motion = AtticMotionPreset.complete.animation(reduceMotion: design.reduceMotion)
        ZStack {
            switch state {
            case .todo, .inProgress:
                if let split = Self.split(subtasks) {
                    let active = m.activeRingWidth(increaseContrast: design.increaseContrast)
                    let inset = m.edgeInset + active / 2
                    let open = tokens.openRing()
                    let track = isDisabled ? tokens.ink(.disabledIcon) : open.withAlpha(open.alpha * Self.trackShare)
                    AtticSegmentedRing(total: split.total, filled: Double(split.total), inset: inset)
                        .stroke(track.color, lineWidth: active)
                        .atticOpenRingProbe(id: probeID, ink: ringInk, foreground: track, disabled: isDisabled)
                    AtticSegmentedRing(total: split.total, filled: Double(split.done), inset: inset)
                        .stroke(colour, lineWidth: active)
                        .animation(motion, value: split.done)
                } else if state == .inProgress {
                    let active = m.activeRingWidth(increaseContrast: design.increaseContrast)
                    Circle().inset(by: m.edgeInset + active / 2).stroke(colour, lineWidth: active)
                        .atticRingProbe(id: probeID, ink: ringInk, tokens: tokens)
                } else {
                    Circle().inset(by: m.edgeInset + width / 2).stroke(openColour, lineWidth: width)
                        .atticOpenRingProbe(id: probeID, ink: ringInk, foreground: openForeground, disabled: isDisabled)
                }
                checkPreview(tokens)
            case .done:
                AtticCompletionMark(
                    completion: completionProgress ?? completion,
                    ring: tokens.color(isDisabled ? .disabledIcon : Self.ringInk), ringWidth: width,
                    disc: tokens.color(isDisabled ? .disabledIcon : .doneFill)
                )
                .opacity(discOpacity)
                AtticCheckShape()
                    .trim(from: 0, to: checkProgress ?? drawnCheck)
                    .stroke(tokens.color(.onDone), style: StrokeStyle(lineWidth: m.checkLineWidth, lineCap: .round, lineJoin: .round))
                    .atticCheckProbe(id: checkProbeID, foreground: tokens.ink(.onDone))
                    .padding(m.checkInset)
                    // The tick lands on pop: it grows from 0.6 on its own
                    // keyframe (never sharing the sweep's transaction, which
                    // a second `withAnimation` interrupted on screen).
                    .keyframeAnimator(initialValue: CGFloat(1), trigger: tickTrigger) { content, scale in
                        content.scaleEffect(scale)
                    } keyframes: { _ in
                        KeyframeTrack {
                            MoveKeyframe(Self.tickStartScale)
                            SpringKeyframe(1, spring: Self.tickSpring())
                        }
                    }
                    .opacity(discOpacity)
            case .backlog:
                let dashed = design.increaseContrast ? m.backlogLineWidthIncreased : m.backlogLineWidth
                let backlogInk: AtticInk = isDisabled ? .disabledIcon : Self.ringInk
                Circle().inset(by: m.edgeInset + dashed / 2)
                    .stroke(openColour, style: StrokeStyle(lineWidth: dashed, dash: m.backlogDash))
                    .atticOpenRingProbe(id: probeID, ink: backlogInk, foreground: openForeground, disabled: isDisabled)
                checkPreview(tokens)
            }
        }
        .frame(width: size, height: size)
        // One confirmation per completion (round 4, review 22): the disc and
        // its check arrive together; the haptic is the command's (the page
        // ticks once when the change saved), never one per drawn circle.
        .onChange(of: state) { old, new in
            guard new == .done, old != .done, checkProgress == nil, completionProgress == nil else { return }
            if design.reduceMotion {
                completion = 1
                drawnCheck = 1
                discOpacity = 0
                withAnimation(motion) { discOpacity = 1 }
            } else {
                completion = 0
                drawnCheck = 0
                discOpacity = 1
                withAnimation(motion) {
                    completion = 1
                    drawnCheck = 1
                }
                tickTrigger &+= 1
            }
        }
        .accessibilityHidden(true)
    }

    /// The done check's shape in the hover grey (v11: the done check's
    /// points), drawn only while the circle itself is hovered.
    @ViewBuilder
    private func checkPreview(_ tokens: AtticColorTokens) -> some View {
        if showsCheckPreview && !isDisabled {
            AtticCheckShape()
                .stroke(tokens.openRing(emphasised: true).color,
                        style: StrokeStyle(lineWidth: Self.previewCheckWidth, lineCap: .round, lineJoin: .round))
                .padding(AtticStatusCircleMetrics.checkInset)
        }
    }

    /// The subtasks that split the ring: nil without any. More ticked than
    /// there are is read as all.
    static func split(_ subtasks: (done: Int, total: Int)?) -> (done: Int, total: Int)? {
        guard let subtasks, subtasks.total > 0 else { return nil }
        return (min(max(0, subtasks.done), subtasks.total), subtasks.total)
    }

    /// The spoken state with the ring's progress: "to do, 2 of 5 subtasks
    /// done". A done task says only "done".
    static func spokenState(_ state: AtticTaskState, subtasks: (done: Int, total: Int)?) -> String {
        guard state != .done, let split = split(subtasks) else { return state.spokenName }
        return state.spokenName + ", " + String(localized: "\(split.done) of \(split.total) subtasks done")
    }
}

/// An arc of the ring, as fractions of a turn clockwise from 12 o'clock.
struct AtticRingArc: Equatable {
    var start: Double
    var end: Double
}

/// The segmented ring (owner's changelog, 27 Oct, option 1c; the gaps and
/// caps are v11's ring code): `total` segments with butt caps, the first
/// gap centred on 12 o'clock, drawn up to `filled` segments (a fraction
/// draws part of the next, so a change of count animates). Above eight it
/// is one continuous arc. The stroke is centred `inset` inside the frame.
struct AtticSegmentedRing: Shape {
    var total: Int
    var filled: Double
    var inset: CGFloat

    /// Above this many subtasks the segments merge into one arc.
    static let maxSegments = 8

    var animatableData: Double {
        get { filled }
        set { filled = newValue }
    }

    /// The gap between segments, in points (v11: 3.2 design px, 2.4 above
    /// five subtasks).
    static func gap(total: Int) -> CGFloat { total > 5 ? 1.2 : 1.6 }

    static func arcs(total: Int, filled: Double, circumference: Double) -> [AtticRingArc] {
        guard total > 0, circumference > 0 else { return [] }
        let filled = min(Double(total), max(0, filled))
        guard filled > 0 else { return [] }
        if total > maxSegments { return [AtticRingArc(start: 0, end: filled / Double(total))] }
        let gap = Double(gap(total: total)) / circumference
        let share = 1 / Double(total), length = share - gap
        return (0..<Int(filled.rounded(.up))).map { index in
            let start = Double(index) * share + gap / 2
            return AtticRingArc(start: start, end: start + length * min(1, filled - Double(index)))
        }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2 - inset
        guard radius > 0 else { return Path() }
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        for arc in Self.arcs(total: total, filled: filled, circumference: 2 * .pi * Double(radius)) {
            // Each arc its own subpath, so no line joins one to the next.
            var segment = Path()
            segment.addArc(center: centre, radius: radius, startAngle: .degrees(-90 + 360 * arc.start),
                           endAngle: .degrees(-90 + 360 * arc.end), clockwise: false)
            path.addPath(segment)
        }
        return path
    }
}

/// Completing: the done disc sweeps in from 12 o'clock while the ring
/// fades. At 1 it is the done disc alone.
private struct AtticCompletionMark: View, Animatable {
    var completion: Double
    let ring: Color
    let ringWidth: CGFloat
    let disc: Color

    var animatableData: Double {
        get { completion }
        set { completion = newValue }
    }

    var body: some View {
        let m = AtticStatusCircleMetrics.self
        let c = min(1, max(0, completion))
        let inset = m.wedgeInset(ringWidth: ringWidth) * (1 - c) + m.edgeInset * c
        ZStack {
            if c < 1 {
                Circle().inset(by: m.edgeInset + ringWidth / 2).stroke(ring, lineWidth: ringWidth).opacity(1 - c)
            }
            AtticWedge(sweep: c, inset: inset).fill(disc)
        }
    }
}

private extension View {
    /// Reports the ring to the appearance check. Done has no ring probe: it
    /// is judged by its check, and its disc is decoration.
    func atticRingProbe(id: UUID, ink: AtticInk, tokens: AtticColorTokens) -> some View {
        atticProbe { specimen in
            AtticProbe(id: id, kind: .icon(name: "status circle"), ink: ink, foreground: tokens.ink(ink), specimen: specimen)
        }
    }

    /// An open ring: named apart ("open status ring") so the appearance
    /// test's `OpenRingException` can hold it to the owner's quiet ring and
    /// nothing else. A disabled ring keeps the disabled icon's 3 : 1.
    func atticOpenRingProbe(id: UUID, ink: AtticInk, foreground: AtticRGBA, disabled: Bool) -> some View {
        atticProbe { specimen in
            AtticProbe(id: id, kind: .icon(name: disabled ? "status circle" : AtticStatusCircle.openRingProbeName),
                       ink: ink, foreground: foreground, specimen: specimen)
        }
    }
}

extension View {
    /// Reports a check mark to the appearance check: its ink on the fill it
    /// is drawn on (read inside the fill, where the stroke never passes),
    /// so a check that is missing or too faint fails.
    func atticCheckProbe(id: UUID, ink: AtticInk = .onDone, foreground: AtticRGBA) -> some View {
        atticProbe { specimen in
            AtticProbe(
                id: id, kind: .icon(name: "check mark"), ink: ink, foreground: foreground,
                specimen: specimen, allowsOverlap: true,
                backgroundSamples: AtticCheckShape.fillOnlyPoints
            )
        }
    }
}

/// A wedge of a disc from 12 o'clock, clockwise (the completion sweep), inset from
/// its frame; a full disc at 1.
struct AtticWedge: Shape {
    var sweep: Double
    var inset: CGFloat

    var animatableData: AnimatablePair<Double, CGFloat> {
        get { AnimatablePair(sweep, inset) }
        set { sweep = newValue.first; inset = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, sweep > 0 else { return Path() }
        if sweep >= 1 { return Path(ellipseIn: r) }
        var path = Path()
        let centre = CGPoint(x: r.midX, y: r.midY)
        path.move(to: centre)
        path.addArc(center: centre, radius: r.width / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * sweep), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// A check mark drawn as one stroke, so `trim` can draw it.
struct AtticCheckShape: Shape {
    /// Points of its frame (unit coordinates) the stroke never reaches:
    /// the lower right and the upper left, inside the fill behind it.
    static let fillOnlyPoints = [CGPoint(x: 0.85, y: 0.85), CGPoint(x: 0.15, y: 0.15), CGPoint(x: 0.8, y: 0.95)]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + rect.width * 0.08, y: rect.minY + rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.84))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.94, y: rect.minY + rect.height * 0.18))
        return path
    }
}

/// The circle as a button with its hit area and VoiceOver name. Its
/// keyboard focus (with Full Keyboard Access) draws Attic's 2 pt ring
/// around the circle in place of the system focus effect.
///
/// Inside a task row or card the circle is not a Tab stop of its own: the
/// row is, and Space does what a click on the circle does, so Tab moves
/// row to row instead of stopping twice per task.
struct AtticStatusButton: View {
    let state: AtticTaskState
    /// Spoken with the state ("to do, high priority"); not drawn.
    let priority: AtticPriority
    /// Ticked and total subtasks: "to do, 1 of 3 subtasks done".
    var subtasks: (done: Int, total: Int)?
    var isDisabled = false
    var isTabStop = true
    /// The row has keyboard focus: the open ring steps up.
    var isEmphasised = false
    /// A click: done, or back from done.
    let onToggle: () -> Void

    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false

    var body: some View {
        Button(action: onToggle) {
            AtticStatusCircle(state: state, subtasks: subtasks,
                              showsCheckPreview: state != .done && (hovered || forced == .hover),
                              isDisabled: isDisabled,
                              isEmphasised: isEmphasised || hovered || forced == .hover)
                .frame(width: AtticControlSize.minimumHitTarget, height: AtticControlSize.minimumHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(AtticUndimmedButtonStyle())
        .focusable(isTabStop)
        .focusEffectDisabled()
        .atticHover { hovered = $0 }
        .atticOwnFocusRing(.circle(diameter: AtticControlSize.statusCircle), isTabStop: isTabStop)
        .disabled(isDisabled)
        .help(state == .done ? String(localized: "Mark as not done") : String(localized: "Complete"))
        .accessibilityLabel(String(localized: "Status"))
        .accessibilityValue([AtticStatusCircle.spokenState(state, subtasks: subtasks), priority.spokenName].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Keyboard focus on a button (with Full Keyboard Access) drawn as Attic's
/// 2 pt ring in place of the system focus effect. The ring follows the
/// button's *own* focus: `Environment.isFocused` is also true inside a
/// focused ancestor (a focused task row), which drew a second ring around
/// the status circle whenever its row had focus. Captures have no focus
/// system; there only the gallery's pinned state draws it.
struct AtticOwnFocusRing: ViewModifier {
    enum Outline {
        /// A circle of this diameter at the centre (radius = d / 2).
        case circle(diameter: CGFloat)
        /// A rounded rectangle of this radius; `height` limits it to the
        /// visible chip inside a taller hit area.
        /// `continuous` keeps Apple's continuous curve under the panel
        /// design's corners (menu and picker rows: Corners B).
        case rounded(radius: CGFloat, height: CGFloat? = nil, width: CGFloat? = nil, continuous: Bool = false)
    }

    let outline: Outline
    /// Whether the control is a Tab stop. One that is not (the status
    /// circle in a task row or card) can never take the keyboard, so its
    /// ring can never show for it: it holds no focus state, which SwiftUI
    /// would re-check on every focus change, and only a pinned ring draws.
    var isTabStop = true
    #if DEBUG
    /// The `atticOwnFocusRing` call's file and line, for the ring census.
    var site = ""
    #endif

    /// The ring shows when the gallery pins it, or when the button has focus
    /// while the keyboard drives; a click that focuses it shows none.
    static func shows(pinned: Bool, focused: Bool, keyboardFocusVisible: Bool) -> Bool {
        pinned || (focused && keyboardFocusVisible)
    }

    @Environment(\.atticCapture) private var capture
    @Environment(\.atticForcedState) private var forced

    func body(content: Content) -> some View {
        if capture == nil, isTabStop {
            #if DEBUG
            content.modifier(AtticLiveOwnFocusRing(outline: outline, pinned: forced == .focused, site: site))
            #else
            content.modifier(AtticLiveOwnFocusRing(outline: outline, pinned: forced == .focused))
            #endif
        } else {
            content.overlay { if forced == .focused { ring } }
        }
    }

    @ViewBuilder
    fileprivate var ring: some View {
        AtticOwnFocusRing.ring(outline)
    }

    @ViewBuilder
    fileprivate static func ring(_ outline: Outline) -> some View {
        switch outline {
        case let .circle(diameter):
            AtticFocusRing(cornerRadius: diameter / 2).frame(width: diameter, height: diameter)
        case let .rounded(radius, height, width, continuous):
            AtticFocusRing(cornerRadius: radius, continuous: continuous).frame(width: width, height: height)
        }
    }
}

private struct AtticLiveOwnFocusRing: ViewModifier {
    let outline: AtticOwnFocusRing.Outline
    let pinned: Bool
    @Environment(\.atticKeyboardFocusVisible) private var keyboardFocusVisible
    #if DEBUG
    var site = ""
    @Environment(\.atticFocusCensusScope) private var scope
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG
        let _ = AtticFocusReaderCensus.noteRingRun("live", scope: scope, site: site)
        #endif
        // A focus binding also installs a SwiftUI focus proxy. Register it
        // only for keyboard navigation, so mouse-driven buttons cannot
        // compete with a live AppKit text editor (R11B-01). The focus state
        // itself lives in the keyboard branch too: a `@FocusState` is a focus
        // reader, re-checked on every focus change in its graph (hidden pages
        // included), so with the mouse no ring holds one.
        if keyboardFocusVisible {
            #if DEBUG
            content.modifier(AtticKeyboardOwnFocusRing(outline: outline, pinned: pinned, scope: scope, site: site))
            #else
            content.modifier(AtticKeyboardOwnFocusRing(outline: outline, pinned: pinned))
            #endif
        } else {
            content
                .overlay { if pinned { AtticOwnFocusRing.ring(outline) } }
        }
    }
}

#if DEBUG
/// DEBUG only: the ring's own focus state, a `@FocusState` wrapped in a
/// dynamic property that counts each re-check of this holder (`update()`
/// runs on every focus re-check, even when the body is skipped). Release
/// builds hold the plain `@FocusState`.
private struct AtticRingFocusState: DynamicProperty {
    @FocusState var focused: Bool
    let scope: String
    let site: String
    init(scope: String, site: String) {
        self.scope = scope
        self.site = site
    }
    func update() { MainActor.assumeIsolated { AtticFocusReaderCensus.noteRingRun("check", scope: scope, site: site) } }
}
#endif

/// The ring while the keyboard drives: built fresh each time the keyboard
/// takes over, with the button's own focus state.
private struct AtticKeyboardOwnFocusRing: ViewModifier {
    let outline: AtticOwnFocusRing.Outline
    let pinned: Bool
    #if DEBUG
    let scope: String
    let site: String
    /// The ring's focus state, counted on each re-check (the census's "check").
    private let ringFocus: AtticRingFocusState

    init(outline: AtticOwnFocusRing.Outline, pinned: Bool, scope: String, site: String) {
        self.outline = outline
        self.pinned = pinned
        self.scope = scope
        self.site = site
        ringFocus = AtticRingFocusState(scope: scope, site: site)
    }
    @State private var censusID = UUID()
    private var focused: Bool { ringFocus.focused }
    private var focusBinding: FocusState<Bool>.Binding { ringFocus.$focused }
    #else
    @FocusState private var focused: Bool
    private var focusBinding: FocusState<Bool>.Binding { $focused }
    #endif

    func body(content: Content) -> some View {
        let shows = AtticOwnFocusRing.shows(pinned: pinned, focused: focused, keyboardFocusVisible: true)
        #if DEBUG
        let _ = AtticFocusReaderCensus.noteRing(censusID, keyboardFocusVisible: true, shown: shows, outline: outline)
        let _ = AtticFocusReaderCensus.noteRingRun("kbd", scope: scope, site: site)
        #endif
        content
            .focused(focusBinding)
            .overlay { if shows { AtticOwnFocusRing.ring(outline) } }
    }
}

extension View {
    /// Attic's focus ring for this button's own keyboard focus.
    @ViewBuilder
    func atticOwnFocusRing(_ outline: AtticOwnFocusRing.Outline, acceptsKeyboardFocus: Bool = true, isTabStop: Bool = true,
                           file: StaticString = #fileID, line: UInt = #line) -> some View {
        if acceptsKeyboardFocus {
            #if DEBUG
            modifier(AtticOwnFocusRing(outline: outline, isTabStop: isTabStop, site: "\(file):\(line)" + (isTabStop ? "" : " notab")))
            #else
            modifier(AtticOwnFocusRing(outline: outline, isTabStop: isTabStop))
            #endif
        } else {
            // Transient feedback must never register a SwiftUI focus proxy
            // while a native editor can be first responder (R11B-01).
            focusable(false)
        }
    }
}

// MARK: - Page tabs

/// ← and → between pages, for the page tabs and the page button while one
/// has keyboard focus: the page to show, clamped to the ends (the same
/// page at an end, still handled), or nil for any other key.
enum AtticPageArrows {
    static func next(from selected: Int, key: KeyEquivalent, modifiers: EventModifiers, count: Int) -> Int? {
        guard modifiers.intersection([.command, .option, .control, .shift]).isEmpty, count > 0 else { return nil }
        let step: Int
        switch key {
        case .leftArrow: step = -1
        case .rightArrow: step = 1
        default: return nil
        }
        return min(max(selected + step, 0), count - 1)
    }
}

extension EnvironmentValues {
    /// Set by `atticTopLineCapsule()`: the tabs sit on the top line's glass,
    /// so the selected page shows no underline.
    @Entry var atticPageTabsOnGlass = false
}

/// Direction A's page tabs under the header ("Now · Backlog · Done"), in
/// place of a page title and the page pill. Phase 0's qualities
/// (2026-09-26): quiet text labels, no chips: 11.5 pt medium, the selected
/// page semibold in the strong ink (owner, 2026-09-27) with a 2 pt
/// underline in the same ink (L1, option B, 2026-09-30), the others in the
/// secondary grey, a hovered one in the task text's ink. Each label keeps
/// its semibold width, so nothing shifts when the selection moves.
///
/// One control for the keyboard: it takes focus once, and ← → move between
/// the pages while it has it (a ring around the selected label, only while
/// the keyboard drives). VoiceOver reads one group, "Pages", with a named,
/// selectable choice per page.
struct AtticPageTabs<Page: Hashable>: View {
    struct Item: Identifiable {
        let page: Page
        let title: String
        /// For UI tests and automation.
        var accessibilityIdentifier: String?
        /// A tag tab's own colour (colour pass): its words in the tag's hue
        /// in every state, the selected tab still semibold and underlined.
        var ink: AtticInk?
        var id: String { title }
    }

    let items: [Item]
    @Binding var selection: Page
    /// The gallery pins a state (hover, focus) on one tab only.
    var statePinnedPage: Page?
    /// What VoiceOver calls the group (All notes: its filters).
    var groupLabel = String(localized: "Pages")

    @Environment(\.atticDesign) private var design
    @Environment(\.atticCapture) private var capture
    @Environment(\.atticForcedState) private var forced
    @Environment(\.atticKeyboardFocusVisible) private var keyboardFocusVisible
    @Environment(\.atticPageTabsOnGlass) private var onGlass
    @FocusState private var focused: Bool
    @State private var hoveredPage: Page?
    @Namespace private var underline

    var body: some View {
        let m = AtticPageTabsMetrics.self
        let selected = items.firstIndex { $0.page == selection } ?? 0
        HStack(spacing: m.spacing) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let isSelected = index == selected
                let pinned = statePinnedPage == item.page ? forced : nil
                let hovered = !isSelected && (pinned == .hover || (pinned == nil && hoveredPage == item.page))
                let ringed = pinned == .focused || (capture == nil && isSelected && focused && keyboardFocusVisible)
                Button { select(item.page) } label: {
                    ZStack(alignment: .leading) {
                        // The semibold width, reserved in every state.
                        AtticText(verbatim: item.title, style: .pageTabSelected, ink: .heading)
                            .fixedSize()
                            .hidden()
                            .accessibilityHidden(true)
                        AtticText(verbatim: item.title, style: isSelected ? .pageTabSelected : .pageTab,
                                  ink: item.ink ?? (isSelected ? .heading : (hovered ? .body : .helper)))
                            .fixedSize()
                    }
                        .frame(height: AtticLayout.pageTabsHeight)
                        .background {
                            if ringed {
                                Color.clear
                                    .atticFocusRing(true, cornerRadius: m.focusRadius)
                                    .padding(.horizontal, -m.focusOutset)
                            }
                        }
                        // A comfortable target around the small label.
                        .contentShape(Rectangle().inset(by: -m.hitOutset))
                        .transaction { $0.animation = nil }
                }
                .buttonStyle(.plain)
                .focusable(false)
                // L1: the active page's underline, which travels to the
                // next label as the tab changes (a swipe's live tab too).
                // On the top line's glass capsule there is none (owner,
                // 2026-10-22): the semibold strong ink marks the page.
                .overlay(alignment: .bottom) {
                    if isSelected && !onGlass {
                        Rectangle()
                            .fill(design.tokens.color(.heading))
                            .frame(height: m.underlineHeight)
                            .matchedGeometryEffect(id: "underline", in: underline)
                            .offset(y: m.underlineHeight + m.underlineGap)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onHover { inside in
                    if inside { hoveredPage = item.page } else if hoveredPage == item.page { hoveredPage = nil }
                }
                .accessibilityLabel(item.title)
                .accessibilityIdentifier(item.accessibilityIdentifier ?? item.title)
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
            }
        }
        // Reduced animations: the underline moves at once.
        .animation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.slide.animation(reduceMotion: false), value: selected)
        .focusable(capture == nil)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down) { press in
            guard let next = AtticPageArrows.next(from: selected, key: press.key, modifiers: press.modifiers, count: items.count)
            else { return .ignored }
            if next != selected { select(items[next].page) }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(groupLabel)
    }

    /// A plain change (round 11): the page that shows the selection moves
    /// itself (the Tasks pager's own spring). Wrapping it in the slide's
    /// animation animated the same change twice, and faded the page it
    /// built in.
    private func select(_ page: Page) {
        selection = page
    }
}

// MARK: - Task row

/// What a task row shows. The design system's own model: Phase 1 fills it
/// from the store.
struct AtticTaskRowModel: Identifiable, Sendable, Equatable {
    struct Due: Sendable, Equatable {
        /// Direction A: red only for overdue; today reads in the body
        /// colour, medium weight; the rest is the quiet secondary grey.
        enum Tone: Sendable, Equatable { case quiet, today, overdue }

        let text: String
        var tone: Tone = .quiet
    }

    var id = UUID()
    var title: String
    var state: AtticTaskState = .todo
    var priority: AtticPriority = .none
    var due: Due?
    /// A date-group heading replaces the visible date, while VoiceOver
    /// still reads the task's own due day.
    var hidesDue = false
    var tags: [String] = []
    var attachments = 0
    var links = 0
    var subtasks: (done: Int, total: Int)?
    var inWindow = false
    /// The task has a live note of its own (Phase 3, the `doc.text` glyph).
    var hasPage = false
    /// A search the title matches: its matches are highlighted (the Done
    /// search, owner item 17).
    var titleMatch: String?
    /// The files drawn as tiles under the meta line (the owner's panel
    /// design): the first few of the task's own files.
    var tileFiles: [TaskImageReference] = []

    /// Round 11: a list skips redrawing a row whose model is unchanged
    /// (the subtask counts are a tuple, compared by hand).
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.state == rhs.state && lhs.priority == rhs.priority
            && lhs.due == rhs.due && lhs.hidesDue == rhs.hidesDue && lhs.tags == rhs.tags && lhs.attachments == rhs.attachments && lhs.links == rhs.links
            && lhs.subtasks?.done == rhs.subtasks?.done && lhs.subtasks?.total == rhs.subtasks?.total
            && lhs.inWindow == rhs.inWindow && lhs.hasPage == rhs.hasPage && lhs.titleMatch == rhs.titleMatch
            && lhs.tileFiles == rhs.tileFiles
    }

    /// Where `titleMatch` occurs in the title (as the search reads it:
    /// case and diacritics ignored).
    var titleMatchRanges: [Range<String.Index>] {
        guard let query = titleMatch?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        var start = title.startIndex
        while start < title.endIndex,
              let found = title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: start..<title.endIndex) {
            ranges.append(found)
            start = found.upperBound
        }
        return ranges
    }

    /// A second line only when the task has tags or subtasks (or a page or
    /// links, or is open in a window); done rows never have one. Files are
    /// not on it: their tiles show them (Accepted 2026-11-01 "Task rows: no
    /// paperclip count"). The due date always stays at the right end of the
    /// title line.
    var hasDetails: Bool {
        state != .done && (!tags.isEmpty || subtasks != nil || hasPage || links > 0 || inWindow)
    }

    /// The due date at the right end of the title line (none once done).
    var trailingDue: Due? {
        state == .done || hidesDue ? nil : due
    }

    var accessibilityDescription: String {
        var parts = [title, state.spokenName]
        if let spoken = priority.spokenName { parts.append(spoken) }
        if let due { parts.append(String(localized: "due \(due.text)")) }
        if !tags.isEmpty { parts.append(String(localized: "tagged \(tags.joined(separator: ", "))")) }
        if let subtasks { parts.append(String(localized: "\(subtasks.done) of \(subtasks.total) subtasks")) }
        if hasPage { parts.append(String(localized: "has a note")) }
        return parts.joined(separator: ", ")
    }
}

/// The priority mark after a task's title (Direction A): High "!!" in the
/// orange mark colour, Medium "!" in the secondary grey, Low "↓" in the
/// same grey (follow-up part 2, option A: Low reads as "lower", never as a
/// warning), None nothing. Done rows show none.
struct AtticPriorityMark: View {
    let priority: AtticPriority
    var disabled = false

    @Environment(\.atticDesign) private var design

    var body: some View {
        switch priority {
        case .high:
            AtticText(verbatim: "!!", style: .priorityMark, ink: disabled ? .disabledText : .priorityMark)
                .colour(disabled ? nil : AtticSurfaceInk.vivid(design.tokens.ink(.priorityMark), tokens: design.tokens))
                .fixedSize()
                .accessibilityHidden(true)
        case .medium:
            AtticText(verbatim: "!", style: .priorityMark, ink: disabled ? .disabledText : .helper)
                .fixedSize()
                .accessibilityHidden(true)
        case .low:
            AtticText(verbatim: "↓", style: .priorityMark, ink: disabled ? .disabledText : .helper)
                .fixedSize()
                .accessibilityHidden(true)
        case .none:
            EmptyView()
        }
    }
}

/// A task row: 34 pt (a 30 pt highlight, 2 pt clear above and below), 48
/// pt with a details line; in the page, the circle's left edge at 16 and
/// the title at 44 (28 and 56 in the panel); highlight inset 8, radius 10.
/// Three click targets: the circle (done, or back), the subtask checklist
/// on the details line (quick look), and the rest (select). Keyboard
/// focusable: a focused row draws the 2 pt accent ring and answers the
/// task keys (`AtticTaskKeys`).
/// Bounds are taken from the row highlight itself, not its drag cell (which
/// may contain expanded subtasks). Only the selected members of a run report
/// an anchor; ordinary rows and individual selected chips need no layout pass.
struct AtticSelectedRunAnchor {
    let bounds: Anchor<CGRect>
    let run: AtticSelectionRun
}

struct AtticSelectedRunBounds: PreferenceKey {
    static var defaultValue: [UUID: AtticSelectedRunAnchor] { [:] }

    static func reduce(value: inout [UUID: AtticSelectedRunAnchor], nextValue: () -> [UUID: AtticSelectedRunAnchor]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newer in newer })
    }
}

/// One raised backing per uninterrupted run, including rows of different
/// heights. A single glass effect has no joins or squared internal corners.
struct AtticJoinedSelectedRuns: View {
    struct Piece {
        let id: UUID
        let frame: CGRect
        let run: AtticSelectionRun
    }

    struct Joined: Identifiable {
        let id: UUID
        var frame: CGRect
    }

    let anchors: [UUID: AtticSelectedRunAnchor]
    @Environment(\.atticDesign) private var design

    static func joined(_ pieces: [Piece]) -> [Joined] {
        let sorted = pieces.filter { !$0.frame.isEmpty }.sorted { $0.frame.minY < $1.frame.minY }
        var joined: [Joined] = []
        var current: Joined?
        for piece in sorted {
            if let previous = current, !piece.run.roundsTop,
               piece.frame.minY <= previous.frame.maxY + 0.5,
               piece.frame.maxY > previous.frame.maxY {
                current?.frame = previous.frame.union(piece.frame)
            } else {
                if let current { joined.append(current) }
                current = Joined(id: piece.id, frame: piece.frame)
            }
            if piece.run.roundsBottom {
                if let finished = current { joined.append(finished) }
                current = nil
            }
        }
        if let current { joined.append(current) }
        return joined
    }

    var body: some View {
        if design.surface == .glass {
            GeometryReader { geometry in
                let pieces = anchors.map { Piece(id: $0.key, frame: geometry[$0.value.bounds], run: $0.value.run) }
                ForEach(Self.joined(pieces)) { group in
                    Color.clear
                        .frame(width: group.frame.width, height: group.frame.height)
                        .atticRaisedMaterial(cornerRadius: TasksRowDesign.radius, interactive: false, edgeLight: true)
                        // The rows' continuous curve (Corners, Accepted 2026-11-13).
                        .environment(\.atticControlCornerExponent, nil)
                        .position(x: group.frame.midX, y: group.frame.midY)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Holds the task rows' hover while their list scrolls (17 Nov 2026, the
/// owner's pick: the tint hold). One per list, driven by the list's live
/// scroll (`TasksScrollKeeper`: AppKit's start and end of a live scroll,
/// momentum included). While it holds, a row's pointer changes are kept,
/// not shown: no row takes or drops the tint, the › or the slide, and the
/// list is not laid out again for them. When it lets go, each row takes the
/// last change it was told, so the row under the pointer is hovered at
/// once. Selection, press and keyboard focus never pass through it. A row
/// with no gate (no list, the gallery, captures) takes hover as before.
@MainActor
final class AtticRowHoverGate {
    private(set) var isHolding = false
    private var held: [AnyHashable: (inside: Bool, apply: (Bool) -> Void)] = [:]

    /// The pointer entered (`true`) or left a row's part: applied now, or
    /// kept until the scroll ends (only the last change for each key).
    func pointer(_ inside: Bool, for key: AnyHashable, apply: @escaping (Bool) -> Void) {
        guard isHolding else { return apply(inside) }
        held[key] = (inside, apply)
    }

    func hold() { isHolding = true }

    /// The scroll ended (or the list went away): every kept change lands.
    func release() {
        guard isHolding else { return }
        isHolding = false
        let pending = held
        held.removeAll()
        for change in pending.values { change.apply(change.inside) }
    }
}

extension EnvironmentValues {
    /// The list's hover gate (`AtticRowHoverGate`); nil: hover as it comes.
    @Entry var atticRowHoverGate: AtticRowHoverGate? = nil
    /// The list's hover for this row (`AtticRowHover`); nil: each hovered
    /// part keeps its own SwiftUI hover region.
    @Entry var atticRowHover: AtticRowHover? = nil
}

/// One list row's hover, told by its list (25 Nov 2026, the list hover
/// tracker). A SwiftUI hover region in every row is hit-tested again after
/// every layout of the list, a scroll's frames included; the list instead
/// finds the row under the pointer from the frames it already measures
/// (`TasksPointer`) and tells only that row. The row's hovered parts (the
/// row, its date, its circle, its ›) measure themselves only while the
/// pointer is in the row, and the list tells each whether it is under the
/// pointer. The list never tells while its gate holds (the tint hold).
@Observable
final class AtticRowHover {
    /// The pointer is in the row (its frame), so its parts measure.
    private(set) var isPointerInside = false
    /// Where the parts' frames are measured (the row's frame's space).
    @ObservationIgnored var space: NamedCoordinateSpace = .named("attic-row-hover-unset")
    /// Asks the list to look again (a part's frame arrived or moved).
    @ObservationIgnored var onPartMoved: (() -> Void)?
    @ObservationIgnored private var parts: [ObjectIdentifier: AtticRowHoverPart] = [:]
    @ObservationIgnored private var point: CGPoint?

    var partCount: Int { parts.count }

    /// The list's answer: the pointer at `point` (in `space`), or not in
    /// the row (nil). Each part is hovered while its frame holds the point.
    func pointer(at point: CGPoint?) {
        self.point = point
        if isPointerInside != (point != nil) { isPointerInside = point != nil }
        for part in parts.values { part.update(point) }
    }

    func add(_ part: AtticRowHoverPart) {
        parts[ObjectIdentifier(part)] = part
        onPartMoved?()
    }

    func remove(_ part: AtticRowHoverPart) {
        parts[ObjectIdentifier(part)] = nil
    }

    func partMoved() { onPartMoved?() }
}

/// One hovered part of a row (`AtticRowHover`), alive only while the
/// pointer is in the row.
@Observable
final class AtticRowHoverPart {
    private(set) var isHovered = false
    @ObservationIgnored var frame: CGRect?

    func update(_ point: CGPoint?) {
        let now = point.map { frame?.contains($0) ?? false } ?? false
        if isHovered != now { isHovered = now }
    }
}

extension View {
    /// The pointer over this part: in a list row that the list tracks
    /// (`AtticRowHover`), told by the list; anywhere else, SwiftUI's own
    /// hover region (`onHover`), as before.
    func atticHover(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(AtticHoverModifier(action: action))
    }
}

private struct AtticHoverModifier: ViewModifier {
    @Environment(\.atticRowHover) private var rowHover
    let action: (Bool) -> Void

    func body(content: Content) -> some View {
        if let rowHover {
            // Measured only while the pointer is in the row: a row the
            // pointer is not in has no hover region and no frame report.
            content.background {
                if rowHover.isPointerInside { AtticRowHoverProbe(row: rowHover, action: action) }
            }
        } else {
            content.onHover(perform: action)
        }
    }
}

private struct AtticRowHoverProbe: View {
    let row: AtticRowHover
    let action: (Bool) -> Void
    @State private var part = AtticRowHoverPart()

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: row.space) } action: { [row, part] frame in
                part.frame = frame
                row.partMoved()
            }
            .onAppear { [row, part] in row.add(part) }
            .onChange(of: part.isHovered) { _, hovered in action(hovered) }
            .onDisappear { [row, part] in
                row.remove(part)
                // The pointer left the row: the part is not hovered.
                if part.isHovered { part.update(nil) }
                action(false)
            }
    }
}

struct AtticTaskRow: View {
    /// The title's ink: the secondary grey once done (T-06 B, owner
    /// 2026-10-15; the filled mark stays), the disabled ink when disabled.
    nonisolated static func titleInk(done: Bool, disabled: Bool) -> AtticInk {
        disabled ? .disabledText : (done ? .helper : .heading)
    }

    /// Whether the row shows its actions button: for the keyboard's row
    /// (and the gallery's focused state), never for the pointer's hover,
    /// which only tints the row.
    nonisolated static func showsActionsButton(forced: AtticControlState?, keyboardFocused: Bool) -> Bool {
        forced == .focused || keyboardFocused
    }

    /// Whether the › shows (Accepted 2026-10-30): while the row is hovered
    /// or selected, never while its title is being renamed.
    nonisolated static func showsOpenButton(hovered: Bool, selected: Bool, renaming: Bool, opens: Bool) -> Bool {
        opens && !renaming && (hovered || selected)
    }

    enum ClickRoute: Equatable { case select, editTitle }

    /// What a click on the row (not on its ring, date or buttons, which take
    /// their own clicks) does: the second click of a double-click edits the
    /// title in place, as Return does (owner, 2026-10-31; it replaces "a
    /// double-click opens the page" of 30 Oct); any other click selects.
    /// The › and ⇧⌘I still open the page.
    nonisolated static func clickRoute(clickCount: Int, edits: Bool) -> ClickRoute {
        edits && clickCount >= 2 ? .editTitle : .select
    }

    /// The click count of the press being handled; 1 when the current event
    /// is not a mouse press (AppKit raises on any other event's count).
    @MainActor static var currentClickCount: Int {
        guard let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp].contains(event.type)
        else { return 1 }
        return event.clickCount
    }

    /// How far the date slides left while the › shows: the ›'s 18 and the
    /// 6 between them (the design's 36 + 12 px).
    nonisolated static func dateSlide(showsOpen: Bool) -> CGFloat {
        showsOpen ? AtticRowOpenMetrics.room : 0
    }

    /// The row's own coordinate space, for its controls' frames.
    static let space = NamedCoordinateSpace.named("AtticTaskRow")

    let model: AtticTaskRowModel
    var isSelected = false
    var selectionRun: AtticSelectionRun = .single
    var isExpanded = false
    /// "Add to page" while a file hovers over the row.
    var dropLabel: String?
    let actions: AtticTaskActions
    /// The subtask count: opens or closes the quick look.
    let onToggleExpanded: () -> Void
    /// A click on the row (Phase 1: selects; the page arrives in Phase 3).
    /// nil opens the page, as the spec's row does.
    var onSelect: (() -> Void)? = nil
    /// Going into the task's page (Accepted 2026-10-30): the › shown while
    /// the row is hovered or selected (and ⇧⌘I). A click on the title just
    /// selects, as the rest of the row does; a double-click edits the title
    /// (owner, 2026-10-31). Nil draws no ›.
    var onOpenPage: (() -> Void)? = nil
    /// The list's focus for this row (↑ ↓ move it); nil keeps its own.
    var focus: AtticRowFocus? = nil
    /// Editing the title in place.
    var titleEditing: AtticTitleEditing? = nil
    /// The date and tags as buttons with their pickers (owner fix 5 C);
    /// nil draws them as text (the Done log, captures).
    var meta: AtticRowMeta? = nil
    /// The quiet actions button (round 10): shown while the pointer is on
    /// the row or the keyboard is on it, it opens the task's whole menu
    /// under itself (the view it passes). nil draws none.
    var onActions: ((NSView?) -> Void)? = nil
    /// The task's files as tiles under the meta line (the owner's panel
    /// design); nil draws none. The page supplies them (thumbnails are the
    /// app's).
    var attachmentTiles: AnyView? = nil

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.atticCapture) private var capture
    @Environment(\.atticKeyboardFocusVisible) private var keyboardFocusVisible
    @Environment(\.atticRowHoverGate) private var hoverGate
    @State private var focused = false
    @State private var hovered = false
    @State private var dateHovered = false
    @State private var probeID = UUID()
    @Environment(\.atticPanelPage) private var ldPage

    private enum HoverPart: Hashable { case row, date }

    /// The pointer over the row or its date, through the list's gate (held
    /// while the list scrolls).
    private func pointer(_ inside: Bool, over part: HoverPart, apply: @escaping (Bool) -> Void) {
        guard let hoverGate else { return apply(inside) }
        hoverGate.pointer(inside, for: [AnyHashable(probeID), AnyHashable(part)], apply: apply)
    }

    #if DEBUG
    /// Test seam: how many times each row's body ran (bounded-update tests).
    static var evaluations: [UUID: Int] = [:]
    /// Test seam: whether each row last drew its ›.
    static var drawsOpen: [UUID: Bool] = [:]
    /// Test seam: each row's keyboard state on its last body run: whether
    /// it held the list's focus, drew its ring, and edited its title.
    struct KeyboardState: Equatable { var focused: Bool; var ring: Bool; var editing: Bool }
    static var keyboardStates: [UUID: KeyboardState] = [:]
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.evaluations[model.id, default: 0] += 1
        #endif
        let tokens = design.tokens
        let m = AtticTaskRowMetrics.self
        let _ = LD.bump("rowBody.\(ldPage?.rawValue ?? "-")")
        let state = AtticStateResolver(forced: forced, isEnabled: isEnabled, isHovered: hovered, isPressed: false, isFocused: false).state
        // Captures have no focus system: FocusState is read only when live.
        // The ring shows only while the keyboard drives (a click shows none).
        let rowFocused = focus?.isFocused ?? focused
        let showsFocusRing = forced == .focused || (forced == nil && isEnabled && rowFocused && keyboardFocusVisible && titleEditing == nil)
        #if DEBUG
        let _ = Self.keyboardStates[model.id] = KeyboardState(focused: rowFocused, ring: showsFocusRing, editing: titleEditing != nil)
        #endif
        let twoLine = model.hasDetails
        // The owner's panel design (2026-10-27): the row is its own
        // highlight (7 above and below the 15 pt lines, no gap between
        // rows), radius 12; files add a line of tiles.
        let d = TasksRowDesign.self
        let done = model.state == .done
        let hasTiles = attachmentTiles != nil && !done
        let pitch = d.height(twoLine: twoLine, tiles: hasTiles)
        let highlightHeight = pitch
        let highlight: AtticRowHighlightStyle? = if state == .pressed {
            .fill(tokens.pressed)
        } else if isSelected, showsFocusRing {
            // L2: the keyboard's row takes the lighter fill under its line.
            .fill(tokens.rowHover)
        } else {
            tokens.rowHighlight(selected: isSelected, hovered: state == .hover, run: isSelected ? selectionRun : .single)
        }
        let disabled = state == .disabled
        // 1A (owner, 17 Nov): the details' greys on a selected or pressed
        // row's fill keep their floor there.
        let onSelectedRow = isSelected || state == .pressed
        let showsOpen = Self.showsOpenButton(hovered: hovered || forced == .hover, selected: isSelected,
                                             renaming: titleEditing != nil, opens: onOpenPage != nil && !disabled)
        #if DEBUG
        let _ = Self.drawsOpen[model.id] = showsOpen
        #endif

        ZStack(alignment: .topLeading) {
            Group {
                if let highlight {
                    if highlight == .raisedChip && selectionRun != .single {
                        // Adjacent selections share one glass layer behind
                        // the list. Drawing a glass effect per row leaves
                        // horizontal seams and rounds their inner corners.
                        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
                    } else {
                        AtticRowHighlight(style: highlight, cornerRadius: d.radius, run: isSelected ? selectionRun : .single, joinOverlap: 0)
                    }
                }
                if dropLabel != nil {
                    AtticDropOutline()
                }
            }
            .frame(height: highlightHeight)
            .anchorPreference(key: AtticSelectedRunBounds.self, value: .bounds) { anchor in
                highlight == .raisedChip && selectionRun != .single
                    ? [model.id: AtticSelectedRunAnchor(bounds: anchor, run: selectionRun)] : [:]
            }
            .padding(.horizontal, AtticLayout.rowHighlightInset)
            .animation(.linear(duration: isSelected ? 0.08 : 0.06), value: isSelected)

            // The circle, centred on the title line, its 28 pt hit area
            // around the 14 pt ring.
            AtticStatusButton(state: model.state, priority: model.priority, subtasks: model.subtasks, isDisabled: disabled, isTabStop: false,
                              isEmphasised: showsFocusRing, onToggle: actions.toggleDone)
                .atticForcedState(nil)
                .atticRowControl()
                .padding(.leading, AtticLayout.circleX + AtticControlSize.statusCircle / 2 - AtticControlSize.minimumHitTarget / 2)
                .padding(.top, d.paddingY + d.line / 2 - AtticControlSize.minimumHitTarget / 2)

            // The title line (title, priority mark, and the date in the
            // right column), the meta line, then the files' tiles.
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: 0) {
                    if let titleEditing, capture == nil {
                        // Keep the title's real text baseline in layout (F-09).
                        AtticText(verbatim: model.title, style: .taskTitle, ink: .heading, truncates: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hidden()
                            .overlay(alignment: .leading) {
                                AtticRowTitleEditor(style: .taskTitle, editing: titleEditing)
                                    .frame(height: m.titleLineHeight)
                                    // The field's 12 pt text sits a point high
                                    // in its line: on the label's glyphs.
                                    .offset(y: 0.5)
                            }
                            .layoutPriority(-1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: AtticPriorityMarkMetrics.titleGap) {
                            AtticText(
                                verbatim: model.title,
                                // The design's 12 pt medium title, in the
                                // primary ink (the secondary grey once done).
                                style: .taskTitle,
                                ink: Self.titleInk(done: done, disabled: disabled),
                                truncates: true,
                                highlights: model.titleMatchRanges
                            )
                            // The title gives way first (review 13).
                            .layoutPriority(-1)
                            .help(model.title)
                            if !done {
                                AtticPriorityMark(priority: model.priority, disabled: disabled)
                            }
                        }
                    }
                    Spacer(minLength: m.trailingMinGap)
                    trailing(disabled: disabled, onSelectedRow: onSelectedRow)
                    if let onActions, capture == nil, !disabled, titleEditing == nil,
                       AtticTaskRow.showsActionsButton(forced: forced, keyboardFocused: showsFocusRing) {
                        // Only for the row the keyboard is on (round 10).
                        AtticRowActionsButton(action: onActions)
                            .padding(.leading, AtticRowActionsMetrics.gap)
                            .transition(.opacity)
                    }
                    if onOpenPage != nil {
                        openButton(shown: showsOpen, disabled: disabled)
                    }
                }
                .frame(height: d.line)
                .animation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.hover.animation(reduceMotion: false),
                           value: showsFocusRing)
                // The › makes room: the date slides left while it shows.
                .animation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.hover.animation(reduceMotion: false),
                           value: showsOpen)
                if twoLine {
                    AtticTaskDetails(model: model, disabled: disabled, isExpanded: isExpanded, onToggleExpanded: onToggleExpanded,
                                     onTags: capture == nil ? meta?.onTags : nil,
                                     tagsPopover: meta.map { meta in
                                         AtticAnchoredPopover(isPresented: tagsPresented(twoLine: true), content: meta.tagPicker)
                                     },
                                     onSelectedRow: onSelectedRow)
                        .frame(height: d.line)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, d.metaTop)
                }
                if hasTiles, let attachmentTiles {
                    attachmentTiles
                        .frame(height: d.tile, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipped()
                        .padding(.top, d.tilesTop)
                }
            }
            .padding(.leading, AtticTaskRowLayout.textX)
            // The date's text ends where the design's capsule text does.
            .padding(.trailing, AtticLayout.rowHighlightInset + d.paddingX + d.dateInset)
            .padding(.top, d.paddingY)
            // "New Tag…" on a row with no tags: the list opens from the start
            // of the text (the details line's start), never the row's centre.
            .background(alignment: .bottomLeading) {
                if !twoLine || model.tags.isEmpty {
                    Color.clear.frame(width: 1, height: 1)
                        .padding(.leading, AtticTaskRowLayout.textX)
                        .atticDropdown(isPresented: tagsPresented(twoLine: false), label: String(localized: "Tags")) { meta?.tagPicker() }
                }
            }
        }
        .frame(height: pitch, alignment: .top)
        .overlay(alignment: .top) {
            if showsFocusRing {
                // L2: one 1 pt line on the highlight's own edge.
                let line = AtticRingMetrics.rowLineWidth
                AtticFocusRing(cornerRadius: d.radius - line, gap: 0, width: line, continuous: true)
                    .frame(height: highlightHeight - line * 2)
                    .padding(.horizontal, AtticLayout.rowHighlightInset + line)
                    .padding(.top, line)
            }
        }
        .contentShape(Rectangle())
        .atticHover { inside in LD.bump("hover"); pointer(inside, over: .row) { hovered = $0 } }
        .onTapGesture {
            guard isEnabled else { return }
            switch Self.clickRoute(clickCount: Self.currentClickCount, edits: actions.editTitle != nil && capture == nil) {
            case .editTitle: actions.editTitle?()
            case .select: (onSelect ?? actions.openPage)()
            }
        }
        .atticTaskFocus($focused, enabled: isEnabled, actions: actions, listCommands: true,
                        live: capture == nil, external: focus, answersKeys: titleEditing == nil)
        // Keep interactive descendants in the accessibility tree: the date
        // is a real button on Backlog rows, just as attachment tiles are
        // individual drag targets. The row retains its spoken description.
        .accessibilityElement(children: titleEditing == nil && !hasTiles && !(meta != nil && model.trailingDue != nil) ? .combine : .contain)
        .accessibilityLabel(model.accessibilityDescription)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { actions.openPage() }
        .atticTaskAccessibilityActions(actions, state: model.state)
        .accessibilityActions {
            if model.subtasks != nil, model.state != .done {
                Button(isExpanded ? String(localized: "Hide subtasks") : String(localized: "Show subtasks"), action: onToggleExpanded)
            }
            // The date and tags controls, for VoiceOver (review 17).
            if let meta, capture == nil {
                Button(String(localized: "Change date"), action: meta.onDate)
                Button(String(localized: "Change tags"), action: meta.onTags)
            }
        }
        .coordinateSpace(Self.space)
        .atticControlProbe(
            twoLine ? "Task row (details)" : "Task row", id: probeID,
            expectedSize: CGSize(width: 0, height: pitch), radius: d.radius, expectedRadius: AtticRadius.taskRow
        )
        #if DEBUG
        .transformEnvironment(\.atticFocusCensusScope) { if $0 == "outside" { $0 = "task-row" } }
        #endif
    }

    /// The right-hand meta: the due date, always here, on the title's
    /// baseline (or "Add to page" while a file hovers over the row).
    @ViewBuilder
    private func trailing(disabled: Bool, onSelectedRow: Bool) -> some View {
        if let dropLabel {
            AtticText(verbatim: dropLabel, style: .dropLabel, ink: .accentText, allowsOverlap: true)
                .fixedSize()
        } else if let due = model.trailingDue {
            if let meta, capture == nil, !disabled {
                // A button (owner fix 5 C): hover shows its pill; a click
                // opens the date picker, which may reach past the panel.
                Button(action: meta.onDate) {
                    AtticDueText(due: due, disabled: disabled, panelDesign: true, onSelectedRow: onSelectedRow)
                        .fixedSize()
                        .background(AtticMetaPill(visible: dateHovered))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .atticHover { inside in pointer(inside, over: .date) { dateHovered = $0 } }
                .atticRowControl()
                .help(String(localized: "Change the date"))
                .accessibilityLabel(String(localized: "Due \(due.text)"))
                .accessibilityHint(String(localized: "Changes the date"))
                .atticDropdown(isPresented: meta.datePresented, label: String(localized: "Date")) { meta.datePicker() }
            } else {
                AtticDueText(due: due, disabled: disabled, panelDesign: true, onSelectedRow: onSelectedRow)
                    .fixedSize()
            }
        } else if let meta, capture == nil {
            // No date yet: "Pick a Date…" opens the picker from here.
            Color.clear.frame(width: 1, height: 1)
                .atticDropdown(isPresented: meta.datePresented, label: String(localized: "Date")) { meta.datePicker() }
        }
    }

    /// The ›, at the end of the title line. Its room grows from nothing to
    /// `AtticRowOpenMetrics.room`, so the date slides left rather than being
    /// covered; the › itself sits on the row's padding, past the date's
    /// text inset, as the design's button sits past the date's capsule.
    private func openButton(shown: Bool, disabled: Bool) -> some View {
        let inset = TasksRowDesign.dateInset
        return AtticRowOpenButton(action: { if !disabled { onOpenPage?() } })
            .opacity(shown ? 1 : 0)
            .frame(width: Self.dateSlide(showsOpen: shown) + inset, height: TasksRowDesign.line, alignment: .trailing)
            .clipped()
            .padding(.trailing, -inset)
            .allowsHitTesting(shown && capture == nil)
            .accessibilityHidden(!shown)
    }

    /// The tag list's presentation, attached where it points: the tags on
    /// the details line, or under the title when there are none.
    private func tagsPresented(twoLine attachedToDetails: Bool) -> Binding<Bool> {
        guard let meta, capture == nil else { return .constant(false) }
        let hasTagsLine = model.hasDetails && !model.tags.isEmpty
        guard attachedToDetails == hasTagsLine else { return .constant(false) }
        return meta.tagsPresented
    }
}

/// A task row's quiet actions button (round 10): "…" in the icon ink, a
/// hover pill like the date's, 22 × 18 on the title line. The row shows it
/// only while the pointer or the keyboard is on it; ⇧⌘I and VoiceOver's
/// "Show actions" open the same menu, so it is hidden from VoiceOver.
struct AtticRowActionsButton: View {
    let action: (NSView?) -> Void

    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false
    @State private var anchor = AtticMenuAnchor.Holder()

    var body: some View {
        let m = AtticRowActionsMetrics.self
        Button { action(anchor.view) } label: {
            AtticIcon(systemName: "ellipsis", size: m.iconSize, weight: m.iconWeight, ink: .icon)
                .frame(width: m.width, height: AtticTaskRowMetrics.metaPillHeight)
                .background(AtticMetaPill(visible: hovered || forced == .hover).padding(.horizontal, AtticTaskRowMetrics.metaPillOutset))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .atticHover { hovered = $0 }
        .background(AtticMenuAnchor(holder: anchor))
        .atticRowControl()
        .help(String(localized: "Actions"))
        .accessibilityHidden(true)
        .accessibilityIdentifier("task-row-actions")
    }
}

/// The ›'s size and room (Accepted 2026-10-30; the design's 36 px button
/// 12 px after the date, its 10 × 16 px chevron; half in points).
enum AtticRowOpenMetrics {
    static let size: CGFloat = 18
    static let gap: CGFloat = 6
    /// What the › takes from the line while it shows: the date slides left
    /// by this much.
    static let room: CGFloat = size + gap
    /// Its grey fill on white, at rest and under the pointer (5 % and 9 %).
    static let fill = 0.05
    static let hoverFill = 0.09
    /// The chevron: the design's 2,2 9,10 2,18 on a 20 px tall box drawn
    /// 16 px tall, stroke 2.6 (so 2.8 × 6.4 pt, a 1.04 pt line).
    static let chevronWidth: CGFloat = 2.8
    static let chevronHeight: CGFloat = 6.4
    static let chevronLine: CGFloat = 1.04
}

/// The row's › (Accepted 2026-10-30): an 18 pt whole superellipse on curve
/// 1.4, a grey fill and chevron in the see-through inks on glass. It opens
/// the task's page; it never takes the keyboard (⇧⌘I does that).
struct AtticRowOpenButton: View {
    let action: () -> Void

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false
    @State private var probeID = UUID()

    var body: some View {
        let m = AtticRowOpenMetrics.self
        let tokens = design.tokens
        Button(action: action) {
            ZStack {
                Squircle(cornerRadius: AtticShape.controlRadius(height: m.size), exponent: AtticShape.controlExponent)
                    .fill(tokens.ink(.heading).withAlpha(hovered || forced == .hover ? m.hoverFill : m.fill).color)
                AtticRowOpenChevron()
                    .stroke(AtticSurfaceInk.toneInk(.groupHeader, tokens: tokens).color,
                            style: StrokeStyle(lineWidth: m.chevronLine, lineCap: .round, lineJoin: .round))
                    .frame(width: m.chevronWidth, height: m.chevronHeight)
            }
            .frame(width: m.size, height: m.size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Captures and tests: the drawn › and its size.
        .atticControlProbe("row-open", id: probeID, expectedSize: CGSize(width: m.size, height: m.size),
                           radius: AtticShape.controlRadius(height: m.size), expectedRadius: m.size / 2)
        .focusable(false)
        .focusEffectDisabled()
        .atticHover { hovered = $0 }
        .animation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.hover.animation(reduceMotion: false), value: hovered)
        .atticRowControl()
        .accessibilityLabel(String(localized: "Open page"))
        .accessibilityIdentifier("task-row-open")
    }
}

/// The ›'s chevron, in its own box.
struct AtticRowOpenChevron: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

/// Controls publish layout anchors; resolving a frame while constructing
/// its preference would make the writer depend on the layout it reports.
private struct AtticRowControlAnchorsKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

/// A control's frame on a 1/256 pt grid (`onAtticRowControlFramesChange`).
func atticControlGrid(_ rect: CGRect) -> CGRect {
    func snap(_ value: CGFloat) -> CGFloat { (value * 256).rounded() / 256 }
    return CGRect(x: snap(rect.minX), y: snap(rect.minY), width: snap(rect.width), height: snap(rect.height))
}

extension View {
    func atticRowControl() -> some View {
        anchorPreference(key: AtticRowControlAnchorsKey.self, value: .bounds) { [$0] }
    }

    /// Resolve the anchors in the row's coordinates. Only actual rectangle
    /// changes reach the input cache; geometry never constructs a writer.
    func onAtticRowControlFramesChange(_ action: @escaping ([CGRect]) -> Void) -> some View {
        overlayPreferenceValue(AtticRowControlAnchorsKey.self) { anchors in
            Color.clear
                // On a 1/256 pt grid: a transform animating at identity
                // (a row's removal) reads its frames with float noise every
                // frame, and each read was a new report. A departing cell
                // then took its row's controls back from a newer cell, and
                // its teardown erased them (RoundN L04).
                .onGeometryChange(for: [CGRect].self) { proxy in anchors.map { atticControlGrid(proxy[$0]) } } action: { frames in
                    action(frames)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A popover and what it shows, handed to the control it must point at.
struct AtticAnchoredPopover {
    var isPresented: Binding<Bool>
    let content: () -> AnyView
}

/// What opens under a row (its subtasks, its files) is uncovered from the
/// top as the rows below make room, on the same spring (V-10): it never
/// shows at its final place over rows still sliding down, nor stays over
/// them as they come back up. A clip, not a mask: no layer is drawn
/// offscreen, and at rest it cuts nothing.
struct AtticTopRevealShape: Shape {
    /// 0: nothing shown; 1: at rest, nothing cut.
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    /// Room around the content its clip leaves alone (focus rings, a
    /// lifted subtask's shadow): only the bottom edge moves.
    static let room: CGFloat = 10_000

    func path(in rect: CGRect) -> Path {
        let open = rect.insetBy(dx: -Self.room, dy: -Self.room)
        guard fraction < 1 else { return Path(open) }
        let bottom = rect.minY + rect.height * max(0, fraction)
        return Path(CGRect(x: open.minX, y: open.minY, width: open.width, height: max(0, bottom - open.minY)))
    }
}

private struct AtticTopReveal: ViewModifier {
    let fraction: CGFloat

    func body(content: Content) -> some View {
        content.clipShape(AtticTopRevealShape(fraction: fraction))
    }
}

extension AnyTransition {
    /// Uncovered from the top as it opens, covered back up as it closes
    /// (`AtticTopRevealShape`).
    static var atticTopReveal: AnyTransition {
        .modifier(active: AtticTopReveal(fraction: 0), identity: AtticTopReveal(fraction: 1))
    }
}

/// A row's date and tags as controls (owner fix 5 C): their clicks and the
/// pickers they open, which the page supplies.
struct AtticRowMeta {
    let onDate: () -> Void
    let onTags: () -> Void
    var datePresented: Binding<Bool>
    var tagsPresented: Binding<Bool>
    /// The same as values: SwiftUI compares a row's inputs by value, and a
    /// binding alone does not tell it the row must redraw its popover.
    var isDateOpen = false
    var isTagsOpen = false
    let datePicker: () -> AnyView
    let tagPicker: () -> AnyView
}

/// A due date as rows and cards show it: overdue red, today the body
/// colour in medium weight, the rest the quiet secondary grey.
struct AtticDueText: View {
    let due: AtticTaskRowModel.Due
    var disabled = false
    /// A Tasks panel row: the design's date grey (`AtticPanelTone.date`).
    var panelDesign = false
    /// On a selected or pressed row's fill: the date grey that keeps its
    /// floor there (1A, owner 17 Nov).
    var onSelectedRow = false

    @Environment(\.atticDesign) private var design

    var body: some View {
        // The owner's panel design: 10 pt tabular digits, the date grey,
        // red when overdue (today reads like any other date).
        switch due.tone {
        case .overdue:
            AtticText(verbatim: due.text, style: .taskDate, ink: disabled ? .disabledText : .dueText)
                .colour(panelDesign && !disabled ? AtticSurfaceInk.vivid(design.tokens.ink(.dueText), tokens: design.tokens) : nil)
        case .today, .quiet:
            AtticText(verbatim: due.text, style: .taskDate, ink: disabled ? .disabledText : .helper)
                .colour(panelDesign && !disabled ? AtticSurfaceInk.toneInk(.date, tokens: design.tokens, onSelectedRow: onSelectedRow) : nil)
        }
    }
}

/// The details line: tags, then the subtask checklist (a control: it opens
/// the quick look), then a page and links, only when present (files show as
/// the row's tiles, never as a count: Accepted 2026-11-01). No
/// separators (owner fix 2, between v16's 4a and 4b): items sit 14 pt
/// apart, each small icon 5 pt before its label.
///
/// Overflow (review 13): everything but the tags keeps its natural width,
/// so the checklist control always stays on the line; the tags take what
/// is left, falling back to "#first +N" and then to a truncated first tag
/// with its "+N". The full list is in VoiceOver and the tag popover.
struct AtticTaskDetails: View {
    let model: AtticTaskRowModel
    let disabled: Bool
    let isExpanded: Bool
    let onToggleExpanded: () -> Void
    /// A click on the tags (the row's tag popover); nil draws plain text.
    var onTags: (() -> Void)? = nil
    /// The row's tag popover, anchored to the tags themselves so its arrow
    /// points at what was clicked (round 5, the owner's item 3).
    var tagsPopover: AtticAnchoredPopover? = nil
    /// On a selected or pressed row's fill: every grey detail (the count
    /// and its box, "In window", the note glyph, the links) takes the grey
    /// that keeps its floor there (1A, owner 17 Nov).
    var onSelectedRow = false

    @Environment(\.atticDesign) private var design

    var body: some View {
        let m = AtticTaskRowMetrics.self
        let text: AtticInk = disabled ? .disabledText : .helper
        let _ = LD.bump("details")
        // The design's meta grey (`AtticPanelTone.meta`); on a selected or
        // pressed row, the grey that keeps its floor there (1A).
        let tone = disabled ? nil : Self.greyInk(tokens: design.tokens, onSelectedRow: onSelectedRow)
        let icon: AtticInk = disabled ? .disabledIcon : .icon
        HStack(spacing: m.detailsItemSpacing) {
            if model.inWindow {
                HStack(spacing: m.detailsIconGap) {
                    AtticIcon(systemName: "macwindow", size: m.detailsIconSize, weight: .light, ink: icon).colour(tone)
                    AtticText("In window", style: .taskMeta, ink: text).colour(tone)
                }
                .fixedSize()
                .layoutPriority(1)
            }
            if !model.tags.isEmpty {
                AtticDetailsTags(tags: model.tags, disabled: disabled, onTags: onTags, popover: tagsPopover)
            }
            if let subtasks = model.subtasks {
                AtticDetailsCountButton(
                    systemName: "checkmark.square", count: "\(subtasks.done)/\(subtasks.total)",
                    isExpanded: isExpanded, disabled: disabled,
                    help: (String(localized: "Hide subtasks"), String(localized: "Show subtasks")),
                    spokenLabel: String(localized: "\(subtasks.done) of \(subtasks.total) subtasks"),
                    hint: (String(localized: "Collapses the quick look"), String(localized: "Expands the quick look")),
                    onSelectedRow: onSelectedRow,
                    action: onToggleExpanded
                )
                .fixedSize()
                .layoutPriority(1)
            }
            if model.hasPage {
                // Phase 3 (`p3-06`, D11): the task has a note of its own. The
                // glyph has no count.
                AtticIcon(systemName: "doc.text", size: m.detailsIconSize, weight: .light, ink: icon).colour(tone)
                    .help(String(localized: "Has a note"))
                    .accessibilityLabel(String(localized: "Has a note"))
                    .fixedSize()
                    .layoutPriority(1)
            }
            if model.links > 0 {
                AtticText(verbatim: String(localized: "\(model.links) links"), style: .taskMeta, ink: text).colour(tone)
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .lineLimit(1)
    }

    /// The grey of "In window", the note glyph and the links count (the
    /// count and its box take the same grey through their own control).
    @MainActor
    static func greyInk(tokens: AtticColorTokens, onSelectedRow: Bool) -> AtticRGBA {
        AtticSurfaceInk.toneInk(.meta, tokens: tokens, onSelectedRow: onSelectedRow)
    }
}

/// The tags on a details line: all of them when they fit, else the first
/// and "+N", else the first truncated with its "+N". A click (with a hover
/// pill, owner fix 5 C) opens the row's tag popover when the row offers it.
private struct AtticDetailsTags: View {
    let tags: [String]
    let disabled: Bool
    let onTags: (() -> Void)?
    var popover: AtticAnchoredPopover? = nil

    @Environment(\.atticDesign) private var design
    @State private var hovered = false

    /// The tags keep the previous app's inline look (owner, 2026-10-29)
    /// inside the design's details line, sitting a short gap apart so
    /// they read as one group.
    private static let spacing = AtticTagMetrics.inlineGap

    var body: some View {
        let _ = LD.bump("tagsBody")
        if LD.variant == "nofit" {
            HStack(spacing: Self.spacing) {
                AtticTagLabel(name: tags[0], disabled: disabled, truncates: true)
                    .atticTagColourMenu(tags[0])
                if tags.count > 1 { more() }
            }
            .ldMark("cand3").ldCount("tags")
            .padding(.trailing, AtticTagMetrics.inlineFillOutset)
        } else {
            ldBody
        }
    }

    @ViewBuilder private var ldBody: some View {
        // Each tag in its own colour (colour pass, owner 2026-10-10).
        let tagLine = ViewThatFits(in: .horizontal) {
            all().ldMark("cand1")
            if tags.count > 1 {
                HStack(spacing: Self.spacing) {
                    AtticTagLabel(name: tags[0], disabled: disabled).fixedSize()
                        .atticTagColourMenu(tags[0])
                    more()
                }
                .ldMark("cand2")
            }
            HStack(spacing: Self.spacing) {
                AtticTagLabel(name: tags[0], disabled: disabled, truncates: true)
                    .atticTagColourMenu(tags[0])
                if tags.count > 1 { more() }
            }
            .ldMark("cand3")
        }
        .ldCount("tags")
        // The last fill's reach, so the next item starts the line's gap after it.
        let content = tagLine.padding(.trailing, AtticTagMetrics.inlineFillOutset)
        if let onTags, !disabled {
            Button(action: onTags) {
                content
                    .background(AtticMetaPill(visible: hovered))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .atticHover { hovered = $0 }
            .atticRowControl()
            .atticDropdown(isPresented: popover?.isPresented ?? .constant(false), label: String(localized: "Tags")) { popover?.content() }
            .help(tags.map { "#" + $0 }.joined(separator: " "))
            .accessibilityLabel(String(localized: "Tags: \(tags.joined(separator: ", "))"))
            .accessibilityHint(String(localized: "Changes the tags"))
        } else {
            content
        }
    }

    private func all() -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(tags, id: \.self) { tag in
                // A right-click on a tag: its Colour ▸ (owner's call, 10-11).
                AtticTagLabel(name: tag, disabled: disabled).fixedSize()
                    .atticTagColourMenu(tag)
            }
        }
    }

    private func more() -> some View {
        AtticText(verbatim: "+\(tags.count - 1)", style: .taskMeta, ink: disabled ? .disabledText : .helper)
            .fixedSize()
    }
}

/// The hover pill behind a row's clickable date or tags (owner fix 5 C):
/// it says "this is a button" without drawing one at rest.
struct AtticMetaPill: View {
    let visible: Bool

    @Environment(\.atticDesign) private var design
    @Environment(\.atticControlCornerExponent) private var cornerExponent

    var body: some View {
        let m = AtticTaskRowMetrics.self
        // In the panel design: `rInner` in the superellipse corner, clamped.
        AtticControlShape.shape(cornerRadius: cornerExponent == nil ? AtticRadius.control(height: m.metaPillHeight)
                                    : AtticTaskRowLayout.innerRadius,
                                exponent: cornerExponent)
            .fill((visible ? design.tokens.chipHover : .clear).color)
            .frame(height: m.metaPillHeight)
            .padding(.horizontal, -m.metaPillOutset)
            .allowsHitTesting(false)
    }
}

/// "☑ 1/3" and "📎 3" on the details line: click targets that open and
/// close the subtasks (the quick look) and the files, each on its own (A1).
/// A glyph and the count, with a hover fill so it reads as a control; its
/// text stays on the details line.
private struct AtticDetailsCountButton: View {
    let systemName: String
    let count: String
    let isExpanded: Bool
    let disabled: Bool
    /// Help and VoiceOver, for what the count opens.
    let help: (open: String, closed: String)
    let spokenLabel: String
    let hint: (open: String, closed: String)
    /// The row's selected or pressed fill is under it.
    var onSelectedRow = false
    let action: () -> Void

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false

    var body: some View {
        let m = AtticSubtaskChecklistMetrics.self
        let radius = AtticRadius.control(height: m.height)
        let hover = !disabled && (forced == .hover || hovered)
        let metaInk = AtticSurfaceInk.toneInk(.meta, tokens: design.tokens,
            overlays: hover ? [design.tokens.hover, design.tokens.chipHover] : [], onSelectedRow: onSelectedRow)
        Button(action: action) {
            HStack(spacing: m.iconGap) {
                AtticIcon(systemName: systemName, size: m.iconSize, weight: .regular, ink: disabled ? .disabledIcon : .icon)
                    .colour(disabled ? nil : metaInk)
                    .frame(width: m.iconSlot)
                // The design's 11 pt meta text in the meta grey.
                AtticText(verbatim: count, style: .taskMeta, ink: disabled ? .disabledText : .helper)
                    .colour(disabled ? nil : metaInk)
            }
            .padding(.horizontal, m.horizontalPadding)
            .frame(height: m.height)
            .background(
                Squircle(cornerRadius: radius, exponent: AtticShape.controlExponent)
                    .fill((hover ? design.tokens.chipHover : .clear).color)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(AtticUndimmedButtonStyle())
        .focusEffectDisabled()
        .atticOwnFocusRing(.rounded(radius: radius, height: m.height))
        .disabled(disabled)
        .atticHover { hovered = $0 }
        .padding(.horizontal, -m.horizontalPadding)
        .frame(height: AtticTaskRowMetrics.rowDetailsLineHeight)
        .atticRowControl()
        .help(isExpanded ? help.open : help.closed)
        .accessibilityLabel(spokenLabel)
        .accessibilityValue(isExpanded ? String(localized: "expanded") : String(localized: "collapsed"))
        .accessibilityHint(isExpanded ? hint.open : hint.closed)
    }
}

/// "Completed today · N": the Now list's done section as a disclosure
/// (owner, 2026-09-26). Its chevron sits centred on the circles' line (›
/// shut, turning to ⌄ open), so the circle column is never empty for it,
/// and its text on the titles' line. Laid out across the row's width.
struct AtticCompletedLine: View {
    let title: String
    let count: Int
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false

    var body: some View {
        let m = AtticCompletedLineMetrics.self
        let hover = forced == .hover || hovered
        Button(action: action) {
            HStack(spacing: 0) {
                AtticIcon(systemName: "chevron.right", size: m.chevronSize, weight: .medium, ink: hover ? .body : .chevron)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: AtticControlSize.statusCircle)
                    .padding(.leading, AtticLayout.circleX)
                    .padding(.trailing, AtticTaskRowLayout.textX - AtticLayout.circleX - AtticControlSize.statusCircle)
                HStack(spacing: m.gap) {
                    AtticText(verbatim: title, style: .sectionToggle, ink: hover ? .body : .helper)
                    AtticText(verbatim: "·", style: .sectionToggle, ink: .helper)
                    AtticText(verbatim: "\(count)", style: .sectionToggle, ink: hover ? .body : .helper)
                }
                Spacer(minLength: 0)
            }
            .frame(height: m.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .atticHover { hovered = $0 }
        .animation(AtticMotionPreset.hover.animation(reduceMotion: design.reduceMotion), value: isExpanded)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityValue(isExpanded ? String(localized: "expanded") : String(localized: "collapsed"))
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Quick look and subtasks

/// A subtask's rounded-square checkbox (tasks keep circles, so the two never
/// look alike). Done matches a done task: filled in the title's ink
/// (`doneFill`) with the inverse tick (`onDone`); the tick is what the
/// appearance check judges.
struct AtticSubtaskCheckbox: View {
    let isDone: Bool
    /// Tasks' subtask box (13, control size Medium); Notes' checklists keep
    /// their own 14 (`NoteChecklistAttachment.boxSize`).
    var size: CGFloat = AtticControlSize.subtaskCheckbox

    @Environment(\.atticDesign) private var design
    @State private var checkProbeID = UUID()
    @State private var probeID = UUID()

    var body: some View {
        let tokens = design.tokens
        let m = AtticSubtaskMetrics.self
        // A true squircle (superellipse, n = 4): the owner's choice, 2026-09-26.
        let shape = Squircle(cornerRadius: size / 2, exponent: AtticRadius.subtaskCheckboxExponent)
        let lineWidth = design.increaseContrast ? m.lineWidthIncreased : m.lineWidth
        ZStack {
            if isDone {
                shape.fill(tokens.color(.doneFill))
                AtticCheckShape()
                    .stroke(tokens.color(.onDone), style: StrokeStyle(lineWidth: m.checkLineWidth, lineCap: .round, lineJoin: .round))
                    .atticCheckProbe(id: checkProbeID, foreground: tokens.ink(.onDone))
                    .padding(m.checkInset)
            } else {
                shape.inset(by: lineWidth / 2).stroke(tokens.color(.priorityNone), lineWidth: lineWidth)
                    .atticProbe { [probeID] specimen in
                        AtticProbe(id: probeID, kind: .icon(name: "subtask checkbox"), ink: .priorityNone, foreground: tokens.ink(.priorityNone), specimen: specimen)
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct AtticSubtaskModel: Identifiable, Sendable {
    var id = UUID()
    var title: String
    var isDone = false
}

/// One subtask line: checkbox and title, 28 pt pitch. With `commands`
/// (round 10: Mark as done, Rename, Move Up, Move Down, Delete) it is a
/// keyboard stop of its own: each command's key works while it has focus,
/// the same commands are its right-click menu and its VoiceOver actions
/// (one list for all three), and `renaming` edits its title in place.
struct AtticSubtaskRow: View {
    /// A done subtask's title is the secondary grey (T-06 B).
    nonisolated static func titleInk(isDone: Bool) -> AtticInk { isDone ? .helper : .body }

    let subtask: AtticSubtaskModel
    let onToggle: () -> Void
    var commands: [AtticMenuCommand] = []
    /// Its title being edited in place (Return, or Rename).
    var renaming: AtticTitleEditing? = nil
    var onDragChanged: ((CGFloat) -> Void)? = nil
    var onDragEnded: ((CGFloat) -> Void)? = nil
    var onDragCancelled: (() -> Void)? = nil
    /// Told when the line gains or loses the keyboard (round 10b), so the
    /// page knows a shortcut is not about the main task.
    var onFocusChange: (Bool) -> Void = { _ in }
    /// A pop-over the page opens from this line (Move to Task…, control
    /// audit item 5), pointing at it.
    var popover: AtticAnchoredPopover? = nil

    @Environment(\.atticCapture) private var capture
    @Environment(\.atticKeyboardFocusVisible) private var keyboardFocusVisible
    @FocusState private var focused: Bool
    @State private var hovered = false
    @State private var anchor = AtticMenuAnchor.Holder()

    var body: some View {
        let m = AtticSubtaskMetrics.self
        let managed = capture == nil && !commands.isEmpty
        // Its title being edited can wrap onto more lines (O17-05): the box
        // stays on the first line, and the line grows downward.
        let editing = renaming != nil && capture == nil
        HStack(alignment: editing ? .top : .center, spacing: m.titleGap) {
            Button(action: onToggle) {
                AtticSubtaskCheckbox(isDone: subtask.isDone)
                    .frame(width: m.hitSize, height: m.hitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, -(m.hitSize - AtticControlSize.subtaskCheckbox) / 2)
            .frame(height: AtticLayout.subtaskPitch)
            if let renaming, capture == nil {
                AtticRowTitleEditor(editing: renaming)
                    .padding(.vertical, (AtticLayout.subtaskPitch - AtticTaskRowMetrics.titleLineHeight) / 2)
            } else {
                // T-06 B (owner, 2026-10-15): a done subtask's title is grey.
                AtticText(verbatim: subtask.title, style: .listBody, ink: Self.titleInk(isDone: subtask.isDone), truncates: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .modifier(AtticSubtaskDrag(changed: onDragChanged, ended: onDragEnded, cancelled: onDragCancelled))
            }
            Spacer(minLength: 0)
            if managed, renaming == nil, hovered || (focused && keyboardFocusVisible) {
                // The main row's quiet actions button (control audit item
                // 5): only while the pointer or the keyboard is on the line.
                AtticRowActionsButton { view in showActions(in: view) }
                    .transition(.opacity)
            }
        }
        .frame(height: editing ? nil : AtticLayout.subtaskPitch)
        .frame(minHeight: AtticLayout.subtaskPitch)
        .background(alignment: .leading) {
            if managed, focused, keyboardFocusVisible, renaming == nil {
                Color.clear
                    .atticFocusRing(true, cornerRadius: AtticRadius.control(height: AtticLayout.subtaskPitch - 4))
                    .padding(.leading, -AtticSpacing.s8)
                    .padding(.vertical, 2)
            }
        }
        .background(alignment: .bottomLeading) {
            if managed { AtticMenuAnchor(holder: anchor, isMenuTrigger: false).frame(width: 1, height: 1).accessibilityHidden(true) }
        }
        .contentShape(Rectangle())
        .modifier(AtticSubtaskCommands(commands: managed && renaming == nil ? commands : [], focused: $focused,
                                       showActions: { showActions(in: nil) }))
        .atticHover { inside in if managed, hovered != inside { hovered = inside } }
        .onChange(of: focused) { _, now in onFocusChange(now) }
        .onDisappear { if focused { onFocusChange(false) } }
        // A page's own Tab order reaches the line (A10).
        .modifier(AtticSubtaskFocusTarget(id: subtask.id, managed: managed, focused: $focused))
        .atticDropdown(isPresented: popover?.isPresented ?? .constant(false), label: String(localized: "Move to Task")) { popover?.content() }
        .accessibilityElement(children: renaming == nil ? .combine : .contain)
        .accessibilityLabel(subtask.title)
        .accessibilityValue(subtask.isDone ? String(localized: "done") : String(localized: "to do"))
        .accessibilityAction(named: Text(subtask.isDone ? "Mark as not done" : "Mark as done"), onToggle)
        .accessibilityActions {
            // The same list as its keys and its menu (the checkbox's own
            // action is above).
            if managed {
                ForEach(commands.filter { !$0.isDisabled && $0.children.isEmpty && !$0.isHeader && $0.shortcut != AtticTaskShortcut.complete }) { command in
                    Button(command.title, action: command.action)
                }
            }
        }
    }

    /// ⇧⌘I and the actions button: the line's commands as a native menu
    /// (type-select and Return work in it), under the button or the line,
    /// placed as a right-click menu is (its submenus' titles whole).
    private func showActions(in view: NSView?) {
        guard !commands.isEmpty, let view = view ?? anchor.view else { return }
        AtticNativeMenu.popUpContextMenu(commands, in: view)
    }
}

/// What a page asks `AtticFocusRequests` for to give a subtask line the
/// keyboard.
struct AtticSubtaskFocusID: Hashable {
    let id: UUID
}

private struct AtticSubtaskFocusTarget: ViewModifier {
    let id: UUID
    let managed: Bool
    var focused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if managed {
            content.atticFocusRequestTarget(AtticSubtaskFocusID(id: id), focused: focused)
        } else {
            content
        }
    }
}

/// A managed subtask's focus, keys and right-click menu (round 10; ⇧⌘I
/// opens the same menu, control audit item 5).
private struct AtticSubtaskCommands: ViewModifier {
    let commands: [AtticMenuCommand]
    var focused: FocusState<Bool>.Binding
    let showActions: () -> Void

    /// The line's Rename (Return, the edit-title shortcut, as on a row).
    static func rename(in commands: [AtticMenuCommand]) -> AtticMenuCommand? {
        commands.first { $0.shortcut == AtticTaskShortcut.editTitle && !$0.isDisabled }
    }

    /// The second press of a double-click (or more).
    static func isDoubleClick(_ event: NSEvent?) -> Bool {
        guard let event, event.type == .leftMouseDown || event.type == .leftMouseUp else { return false }
        return event.clickCount >= 2
    }

    func body(content: Content) -> some View {
        if commands.isEmpty {
            content
        } else {
            content
                .focusable()
                .focused(focused)
                .focusEffectDisabled()
                // A click on the line gives it the keyboard (its box keeps
                // its own click); a double-click edits its title in place,
                // as a task's does (O17-03). The second click of a pair
                // arrives as a click of its own, so a single click is never
                // held back waiting for a second.
                .onTapGesture {
                    if Self.isDoubleClick(NSApp.currentEvent), let rename = Self.rename(in: commands) {
                        rename.action()
                    } else {
                        focused.wrappedValue = true
                    }
                }
                .onKeyPress(phases: .down) { press in
                    guard !AtticTextInput.hasKeyboard else { return .ignored }
                    return AtticMenuCommand.performSubtaskKey(key: press.key, characters: press.characters,
                                                              modifiers: press.modifiers, in: commands, showActions: showActions)
                }
                .atticContextMenu { commands }
        }
    }
}

/// The quick look: the row expands in place into its subtasks and "Add
/// subtask". Aligned to the row's text column.
struct AtticQuickLook: View {
    let subtasks: [AtticSubtaskModel]
    let onToggle: (AtticSubtaskModel) -> Void
    let onAddSubtask: () -> Void
    /// Each subtask's commands (round 10: rename, delete, reorder); none
    /// draws plain lines (captures).
    var commands: (AtticSubtaskModel) -> [AtticMenuCommand] = { _ in [] }
    /// A subtask line gained (true) or lost (false) the keyboard.
    var onFocusChange: (UUID, Bool) -> Void = { _, _ in }
    /// The subtask whose title is being edited in place.
    var renaming: (id: UUID, editing: AtticTitleEditing)? = nil
    /// While a subtask is being written (Phase 1): an unticked box and the
    /// title field in place of "Add subtask". Return adds it and keeps the
    /// field for the next one; Esc stops.
    var newSubtask: AtticTitleEditing? = nil
    /// A pop-over open from one subtask's line (Move to Task…).
    var popover: (id: UUID, popover: AtticAnchoredPopover)? = nil
    /// The same completion-group move as the keys and row menu, committed
    /// only on release, so the whole drag is one Undo step.
    var onReorder: ((UUID, Int, [UUID]) -> Void)? = nil
    @State private var drag: AtticReorderPosition?
    @State private var translation: CGFloat = 0

    @Environment(\.atticCapture) private var capture
    @Environment(\.atticDesign) private var design

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(subtasks) { subtask in
                AtticSubtaskRow(subtask: subtask, onToggle: { onToggle(subtask) }, commands: commands(subtask),
                                renaming: renaming?.id == subtask.id ? renaming?.editing : nil,
                                onDragChanged: onReorder == nil ? nil : { updateDrag(subtask, by: $0) },
                                onDragEnded: onReorder == nil ? nil : { amount in
                                    updateDrag(subtask, by: amount)
                                    if let drag { onReorder?(subtask.id, drag.targetIndex, drag.group) }
                                    drag = nil
                                    translation = 0
                                },
                                onDragCancelled: {
                                    withAnimation(design.reduceMotion ? AtticMotionScale.reducedChange : AtticMotionPreset.failReturn.animation(reduceMotion: false)) {
                                        drag = nil
                                        translation = 0
                                    }
                                },
                                onFocusChange: { onFocusChange(subtask.id, $0) },
                                popover: popover?.id == subtask.id ? popover?.popover : nil)
                    .offset(y: drag?.id == subtask.id ? translation : drag.map {
                        AtticReorderSupport.offset(of: subtask.id, in: $0, heights: { _ in AtticLayout.subtaskPitch })
                    } ?? 0)
                    .background {
                        if drag?.id == subtask.id {
                            AtticReorderLiftModifier.shape.fill(design.tokens.recessed.color)
                                .offset(y: translation)
                        }
                    }
                    .zIndex(drag?.id == subtask.id ? 1 : 0)
            }
            if let newSubtask, capture == nil {
                // It grows with its text (O17-05), the box on its first line.
                HStack(alignment: .top, spacing: AtticSubtaskMetrics.titleGap) {
                    AtticSubtaskCheckbox(isDone: false)
                        .frame(height: AtticLayout.subtaskPitch)
                    AtticRowTitleEditor(editing: newSubtask)
                        .padding(.vertical, (AtticLayout.subtaskPitch - AtticTaskRowMetrics.titleLineHeight) / 2)
                }
                .frame(minHeight: AtticLayout.subtaskPitch)
            } else {
                AtticQuietAction(systemName: "plus", title: String(localized: "Add subtask"), action: onAddSubtask)
            }
        }
        .padding(.leading, AtticTaskRowLayout.textX)
        .padding(.trailing, AtticLayout.rowHighlightInset)
        .padding(.bottom, AtticQuickLookMetrics.bottomPadding)
    }

    private func updateDrag(_ subtask: AtticSubtaskModel, by amount: CGFloat) {
        let group = drag?.group ?? subtasks.filter { $0.isDone == subtask.isDone }.map(\.id)
        guard let start = drag?.startIndex ?? group.firstIndex(of: subtask.id) else { return }
        translation = amount
        let target = AtticReorderSupport.target(start: start, translation: amount,
            group: group, heights: { _ in AtticLayout.subtaskPitch })
        drag = AtticReorderPosition(id: subtask.id, group: group, startIndex: start, targetIndex: target)
    }
}

/// Only the title starts a subtask drag. Checkbox, actions, text editors
/// and popovers keep their own gestures. A cancelled gesture settles back.
private struct AtticSubtaskDrag: ViewModifier {
    let changed: ((CGFloat) -> Void)?
    let ended: ((CGFloat) -> Void)?
    let cancelled: (() -> Void)?
    @GestureState private var dragging = false
    @State private var cancellation = AtticDragCancellation()
    func body(content: Content) -> some View {
        content.gesture(changed == nil ? nil : DragGesture(minimumDistance: 4)
            .updating($dragging) { _, state, _ in state = true }
            .onChanged {
                cancellation.begin(in: NSApp.currentEvent?.window ?? NSApp.keyWindow) { cancelled?() }
                guard !cancellation.isCancelled else { return }
                changed?($0.translation.height)
            }
            .onEnded {
                cancellation.poll()
                if !cancellation.isCancelled { ended?($0.translation.height) }
                cancellation.end()
            })
            .onChange(of: dragging) { _, now in
                if !now { cancellation.cancel(); cancellation.end() }
            }
            .onDisappear { cancellation.cancel(); cancellation.end() }
    }
}

/// A quiet text action inside content ("Add subtask", "Open page"): no
/// raised material, a hover fill, helper or label ink.
struct AtticQuietAction: View {
    let systemName: String?
    let title: String
    var trailingChevron = false
    var emphasised = false
    let action: () -> Void

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @State private var hovered = false

    var body: some View {
        let m = AtticQuietActionMetrics.self
        let hover = forced == .hover || hovered
        // The fill's inner padding is the same on both sides of what it
        // holds (O17-14): a leading icon's ink sits inside its slot, so the
        // fill starts that much later; the icon and the label stay where
        // they are, on the text column.
        let leading = m.horizontalPadding - (systemName.map(Self.iconInset) ?? 0)
        // And the label's last letter stops short of its advance.
        let trailing = m.horizontalPadding - (trailingChevron ? 0 : Self.trailingBearing(title, style: emphasised ? .controlLabel : .body))
        Button(action: action) {
            HStack(spacing: m.gap) {
                if let systemName {
                    AtticIcon(systemName: systemName, size: m.iconSize, weight: .medium, ink: .icon)
                        .frame(width: m.iconSlot)
                }
                AtticText(verbatim: title, style: emphasised ? .controlLabel : .body, ink: emphasised ? .label : .helper)
                if trailingChevron {
                    AtticIcon(systemName: "chevron.right", size: m.chevronSize, weight: .semibold, ink: .chevron)
                        .padding(.leading, -m.chevronPullIn)
                }
            }
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .frame(height: m.height)
            .background(
                Squircle(cornerRadius: AtticRadius.control(height: m.height), exponent: AtticShape.controlExponent)
                    .fill((hover ? design.tokens.chipHover : .clear).color)
            )
            .padding(.leading, -leading)
            .padding(.trailing, -trailing)
            .frame(height: AtticLayout.subtaskPitch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .atticHover { hovered = $0 }
    }

    /// How far a leading symbol's ink starts inside its slot (the slot is
    /// wider than most symbols, and a symbol's own box is wider than its
    /// ink): measured from the drawn symbol, once per symbol.
    static func iconInset(_ systemName: String) -> CGFloat {
        if let known = iconInsets[systemName] { return known }
        let m = AtticQuietActionMetrics.self
        let configuration = NSImage.SymbolConfiguration(pointSize: m.iconSize, weight: .medium)
        guard let image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?.withSymbolConfiguration(configuration),
              image.size.width > 0, image.size.height > 0 else { return 0 }
        let scale: CGFloat = 4
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(image.size.width * scale)),
                                         pixelsHigh: Int(ceil(image.size.height * scale)), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return 0 }
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        let firstInk = (0..<rep.pixelsWide).first { x in
            (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.3 }
        } ?? 0
        let inset = max(0, (m.iconSlot - image.size.width) / 2 + CGFloat(firstInk) / scale)
        iconInsets[systemName] = inset
        return inset
    }

    private static var iconInsets: [String: CGFloat] = [:]

    /// The room after a label's last letter's ink inside the label's laid
    /// out width (its advance, rounded up to a whole point as a text view
    /// lays it out), measured once per label.
    static func trailingBearing(_ title: String, style: AtticTextStyle) -> CGFloat {
        let key = "\(style)|\(title)"
        if let known = trailingBearings[key] { return known }
        let text = NSAttributedString(string: title, attributes: [.font: style.nsFont])
        let ink = text.boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                                    options: [.usesDeviceMetrics, .usesLineFragmentOrigin])
        let bearing = ink.isEmpty ? 0 : min(AtticQuietActionMetrics.horizontalPadding, max(0, ceil(text.size().width) - ink.maxX))
        trailingBearings[key] = bearing
        return bearing
    }

    private static var trailingBearings: [String: CGFloat] = [:]
}

// MARK: - Task card

/// What a task card can do beyond a row's actions. Every callback is
/// required: each drawn control is wired.
struct AtticTaskCardActions {
    /// The chevron, and VoiceOver "Expand" / "Collapse".
    let toggleExpanded: () -> Void
    /// A subtask's checkbox.
    let toggleSubtask: (AtticSubtaskModel) -> Void
    /// "Add subtask".
    let addSubtask: () -> Void
    /// "Open in Tasks": shows the task in the panel's Tasks page.
    let openInTasks: () -> Void
}

/// The task card that lives in notes and task pages: recessed and flat
/// inside content (radius 10, no border). Collapsed: circle, title and a
/// details line when there are details. Expanded: subtasks you can tick,
/// "Add subtask", then "Open in Tasks" and "Open page". Keyboard focusable
/// with the 2 pt accent ring; Space, ⌥Space and ⌘Return work as on a row.
struct AtticTaskCard: View {
    let model: AtticTaskRowModel
    var subtasks: [AtticSubtaskModel] = []
    var isExpanded = false
    /// The note or page the card sits in, for VoiceOver ("card, in note Launch sync").
    var container: String?
    let actions: AtticTaskActions
    let cardActions: AtticTaskCardActions

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.atticCapture) private var capture
    @State private var focused = false
    @State private var hovered = false
    @State private var probeID = UUID()

    var body: some View {
        let tokens = design.tokens
        let m = AtticTaskCardMetrics.self
        let shape = RoundedRectangle(cornerRadius: AtticRadius.tile, style: .continuous)
        let hover = forced == .hover || hovered
        let showsFocusRing = forced == .focused || (forced == nil && isEnabled && focused)
        let fill = hover ? tokens.hover.over(tokens.recessed) : tokens.recessed
        let hitInset = (AtticControlSize.minimumHitTarget - AtticControlSize.statusCircle) / 2
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                AtticStatusButton(state: model.state, priority: model.priority, subtasks: model.subtasks, isTabStop: false, onToggle: actions.toggleDone)
                    .atticForcedState(nil)
                    .padding(.leading, m.leadingInset - hitInset)
                    .padding(.top, m.circleTop)
                VStack(alignment: .leading, spacing: AtticTaskRowMetrics.titleToDetails) {
                    AtticText(verbatim: model.title, style: .rowTitle, ink: model.state == .done ? .helper : .body, truncates: true)
                        .frame(height: m.titleHeight)
                    if model.hasDetails || model.subtasks != nil {
                        AtticCardDetails(model: model)
                            .frame(height: AtticTaskRowMetrics.detailsLineHeight)
                            .padding(.top, -m.detailsPullUp)
                            .padding(.bottom, m.detailsBottom)
                    }
                }
                .padding(.leading, m.circleToTitle)
                Spacer(minLength: AtticTaskRowMetrics.trailingMinGap)
                Button(action: cardActions.toggleExpanded) {
                    ZStack {
                        if isExpanded {
                            AtticIcon(systemName: "chevron.up", size: m.chevronSize, weight: .semibold, ink: .chevron).transition(.opacity)
                        } else {
                            AtticIcon(systemName: "chevron.down", size: m.chevronSize, weight: .semibold, ink: .chevron).transition(.opacity)
                        }
                    }
                    .frame(width: m.chevronHitSize.width, height: m.chevronHitSize.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? String(localized: "Collapse") : String(localized: "Expand"))
                .padding(.trailing, m.trailingInset)
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(subtasks) { subtask in
                        AtticSubtaskRow(subtask: subtask) { cardActions.toggleSubtask(subtask) }
                    }
                    AtticQuietAction(systemName: "plus", title: String(localized: "Add subtask"), action: cardActions.addSubtask)
                    HStack {
                        AtticQuietAction(systemName: nil, title: String(localized: "Open in Tasks"), emphasised: true, action: cardActions.openInTasks)
                        Spacer()
                        AtticQuietAction(systemName: "doc.text", title: String(localized: "Open files"), emphasised: true, action: actions.openPage)
                    }
                    .padding(.top, m.actionsTop)
                }
                .padding(.leading, m.expandedLeading)
                .padding(.trailing, m.expandedTrailing)
                .padding(.bottom, m.expandedBottom)
                .transition(AtticMotionPreset.expand.transition(reduceMotion: design.reduceMotion, edge: nil, anchor: .top))
            }
        }
        .background {
            ZStack {
                shape.fill(fill.color)
                if let border = tokens.recessedBorder { shape.strokeBorder(border.color, lineWidth: AtticHairline.contrastBorder) }
            }
        }
        .atticFocusRing(showsFocusRing, cornerRadius: AtticRadius.tile)
        .contentShape(shape)
        .onHover { hovered = $0 }
        .atticTaskFocus($focused, enabled: isEnabled, actions: actions, listCommands: false, live: capture == nil)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityActions {
            Button(isExpanded ? String(localized: "Collapse") : String(localized: "Expand"), action: cardActions.toggleExpanded)
        }
        .atticTaskAccessibilityActions(actions, state: model.state)
        .accessibilityActions {
            Button(String(localized: "Open in Tasks"), action: cardActions.openInTasks)
        }
        .atticControlProbe("Task card", id: probeID, expectedSize: nil, radius: AtticRadius.tile, expectedRadius: AtticRadius.tile)
    }

    private var accessibilityLabel: String {
        var label = model.accessibilityDescription + ", " + String(localized: "card")
        if let container { label += ", " + String(localized: "in \(container)") }
        return label
    }
}

private struct AtticCardDetails: View {
    let model: AtticTaskRowModel

    var body: some View {
        let m = AtticTaskCardMetrics.self
        HStack(spacing: m.detailsGap) {
            if let due = model.due {
                HStack(spacing: m.detailsIconGap) {
                    AtticIcon(systemName: "calendar", size: AtticTaskRowMetrics.detailsIconSize, ink: due.tone == .overdue ? .priorityHigh : .icon)
                    AtticDueText(due: due)
                }
            }
            ForEach(model.tags, id: \.self) { AtticTagChip(name: $0) }
            if let subtasks = model.subtasks {
                AtticText(verbatim: "\(subtasks.done)/\(subtasks.total)", style: .count, ink: .helper)
            }
        }
    }
}

// MARK: - Tag

/// A tag set in a line of text: `#word` in the tag's colour with no pill
/// (owner's changelog, 27 Oct). A hover draws a soft fill that reaches
/// past the words without moving them. Disabled, it is the disabled grey.
struct AtticTagLabel: View {
    let name: String
    var style: AtticTextStyle = .rowMeta
    var disabled = false
    var hovered = false
    var truncates = false

    @Environment(\.atticDesign) private var design
    @Environment(\.atticTagColouring) private var colouring

    var body: some View {
        let tokens = design.tokens
        let hue = colouring.hue(for: name)
        let fill = Self.fill(hovered: hovered, disabled: disabled, tokens: tokens)
        AtticText(verbatim: "#" + name, style: style, ink: disabled ? .disabledText : hue.ink, truncates: truncates)
            .colour(disabled ? nil : AtticSurfaceInk.tagInk(hue, tokens: tokens))
            .background(
                Squircle(cornerRadius: .greatestFiniteMagnitude, exponent: AtticShape.controlExponent)
                    .fill(fill.color)
                    .padding(.horizontal, -AtticTagMetrics.inlineFillOutset)
            )
    }

    /// Coloured text with no pill (owner's changelog, 27 Oct; on glass
    /// since 2026-10-29): only a hover draws a fill. Disabled, none.
    static func fill(hovered: Bool, disabled: Bool, tokens: AtticColorTokens) -> AtticRGBA {
        hovered && !disabled ? tokens.hover.over(.clear) : .clear
    }
}

/// A tag's colour dot (the tag picker's rows, Settings).

/// A tag in its colour, sentence of `#word`. `inline` sits in a details
/// line; `chip` is a pill of the tag's hue that follows the control corner
/// rule (18 tall, radius 7.5). A right-click offers the tag menu's Colour
/// row where colours can change.
struct AtticTagChip: View {
    enum Style { case chip, inline }

    let name: String
    var style: Style = .chip
    var isSelected = false

    @Environment(\.atticDesign) private var design
    @Environment(\.atticForcedState) private var forced
    @Environment(\.atticTagColouring) private var colouring
    @State private var hovered = false
    @State private var probeID = UUID()

    var body: some View {
        let tokens = design.tokens
        let height = AtticControlSize.tagHeight
        let radius = AtticRadius.control(height: height)
        let hover = forced == .hover || hovered
        let hue = colouring.hue(for: name)
        let fill: AtticRGBA = isSelected ? tokens.tagFillSelected(hue) : (hover ? tokens.hover.over(tokens.tagFill(hue)) : tokens.tagFill(hue))
        switch style {
        case .inline:
            AtticTagLabel(name: name)
        case .chip:
            AtticText(verbatim: "#" + name, style: .tag, ink: hue.ink)
                .padding(.horizontal, AtticTagMetrics.horizontalPadding)
                .frame(height: height)
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill.color))
                .onHover { hovered = $0 }
                .accessibilityLabel(String(localized: "Tag \(name)"))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .atticTagColourMenu(name)
                .atticControlProbe("Tag", id: probeID, expectedSize: nil, radius: radius,
                                   expectedRadius: AtticRadius.control(height: AtticControlSize.tagHeight))
        }
    }
}

extension View {
    /// The tag menu's Colour row on a right-click, where colours can change
    /// (colour pass, owner 2026-10-10).
    func atticTagColourMenu(_ tag: String) -> some View {
        modifier(AtticTagColourMenu(tag: tag))
    }
}

private struct AtticTagColourMenu: ViewModifier {
    let tag: String
    @Environment(\.atticTagColouring) private var colouring

    func body(content: Content) -> some View {
        let commands = LD.variant == "nomenu" ? [] : colouring.colourCommands(for: tag)
        let _ = LD.bump("tagMenu")
        if commands.isEmpty {
            content
        } else {
            content.atticContextMenu { commands }
        }
    }
}

/// NSTextField's editor consumes an empty Backspace before SwiftUI's key
/// handlers. Its delegate exposes that one command without intercepting
/// app-wide keys or changing typing, selection, input methods or Undo.
struct AtticSubtaskTitleField: NSViewRepresentable {
    let editing: AtticTitleEditing
    let color: NSColor
    func makeCoordinator() -> Coordinator { Coordinator(editing) }
    func makeNSView(context: Context) -> NSTextField {
        let field = Self.makeField()
        field.delegate = context.coordinator
        PanelPageKeyboard.tag(field, context.environment)
        return field
    }

    /// The field as the row uses it (internal for the tests).
    static func makeField() -> NSTextField {
        let field = AtticSubtaskTextField()
        let cell = AtticSubtaskTitleCell()
        cell.editor.isFieldEditor = true
        field.cell = cell
        field.isEditable = true
        field.isSelectable = true
        // It wraps and grows with its text (O17-05); Return still saves.
        cell.usesSingleLineMode = false
        cell.wraps = true
        cell.isScrollable = false
        cell.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = AtticTextStyle.rowTitle.nsFont
        return field
    }
    /// As tall as its wrapped text, from one line up to the composers'
    /// most lines; past that it scrolls inside.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: Self.height(of: editing.text.wrappedValue, width: width,
                                                       font: field.font ?? AtticTextStyle.rowTitle.nsFont))
    }

    /// The field's height for `text` wrapped at `width` (pure, tested).
    static func height(of text: String, width: CGFloat, font: NSFont) -> CGFloat {
        let measure = NSTextFieldCell(textCell: text.isEmpty ? " " : text)
        measure.font = font
        measure.wraps = true
        measure.usesSingleLineMode = false
        measure.isBordered = false
        measure.lineBreakMode = .byWordWrapping
        let used = measure.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height
        let line = ceil(NSLayoutManager().defaultLineHeight(for: font))
        let lines = max(1, Int((used / line - 0.01).rounded(.up)))
        return AtticTokenFieldGrowth.height(lines: lines, lineHeight: line,
                                            minHeight: AtticTaskRowMetrics.titleLineHeight, maxLines: AtticComposerMetrics.maxLines)
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.editing = editing
        if context.coordinator.lastText != editing.text.wrappedValue {
            context.coordinator.lastText = editing.text.wrappedValue
            context.coordinator.finished = false
        }
        (field.cell as? AtticSubtaskTitleCell)?.editor.editing = editing
        field.textColor = color
        field.placeholderString = editing.placeholder
        field.setAccessibilityLabel(editing.accessibilityLabel)
        if field.stringValue != editing.text.wrappedValue { field.stringValue = editing.text.wrappedValue }
        guard !context.coordinator.focused else { return }
        context.coordinator.focused = true
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window, window.isKeyWindow, !field.isHiddenOrHasHiddenAncestor else { return }
            window.makeFirstResponder(field)
            (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (field.stringValue as NSString).length, length: 0))
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var editing: AtticTitleEditing
        var focused = false
        var finished = false
        var reclaims = 0
        var lastText: String?
        init(_ editing: AtticTitleEditing) { self.editing = editing }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            // One title: a pasted line break becomes a space (the field
            // wraps, so it would take one).
            if field.stringValue.rangeOfCharacter(from: .newlines) != nil {
                let editor = field.currentEditor() as? NSTextView
                let caret = editor?.selectedRange()
                field.stringValue = field.stringValue.components(separatedBy: .newlines).joined(separator: " ")
                if let caret { editor?.setSelectedRange(caret) }
            }
            editing.text.wrappedValue = field.stringValue
            editing.didEdit?()
            lastText = field.stringValue
            finished = false
        }
        func controlTextDidEndEditing(_ notification: Notification) {
            guard !finished, let field = notification.object as? NSTextField, field.window?.isKeyWindow == true else { return }
            if AtticRowTitleEditor.isPersonsDeparture(NSApp.currentEvent?.type) || reclaims >= 2 {
                finished = editing.commit()
            } else {
                reclaims += 1
                DispatchQueue.main.async { [weak field, weak self] in
                    guard let self, !self.finished, let field, !field.isHiddenOrHasHiddenAncestor else { return }
                    field.window?.makeFirstResponder(field)
                }
            }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if command == #selector(NSResponder.deleteBackward(_:)), textView.string.isEmpty {
                // Mark finished before the model removes this editor: a
                // resulting focus loss must never commit its stale draft.
                finished = true
                if editing.emptyBackspace?() == true { return true }
                finished = false
                return false
            }
            if command == #selector(NSResponder.insertNewline(_:)) {
                let saved = (editing.submit ?? editing.commit)()
                finished = saved && editing.text.wrappedValue == textView.string
                return true
            }
            if command == #selector(NSResponder.cancelOperation(_:)) {
                finished = true
                editing.cancel()
                return true
            }
            return false
        }
    }
}

final class AtticSubtaskTitleCell: NSTextFieldCell {
    let editor = AtticSubtaskFieldEditor()
    override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }

    /// V-12: the text sits in whole lines, with the row's spare height
    /// (18 pt title line, 16 pt text line) split evenly above and below,
    /// drawn and edited alike: grown to its most lines, the field shows
    /// exactly that many, never half a line at its bottom or a sliver of
    /// the line above at its top.
    static func textRect(forBounds rect: NSRect, font: NSFont?) -> NSRect {
        let line = AtticLineSnap.lineHeight(of: font ?? AtticTextStyle.rowTitle.nsFont)
        guard line > 0, rect.height > line else { return rect }
        let whole = (rect.height / line).rounded(.down) * line
        return rect.insetBy(dx: 0, dy: (rect.height - whole) / 2)
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        super.drawingRect(forBounds: Self.textRect(forBounds: rect, font: font))
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: Self.textRect(forBounds: rect, font: font), in: controlView, editor: textObj, delegate: delegate, event: event)
        fitEditor(textObj, in: controlView)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: Self.textRect(forBounds: rect, font: font), in: controlView, editor: textObj, delegate: delegate,
                     start: selStart, length: selLength)
        fitEditor(textObj, in: controlView)
    }

    /// V-12: AppKit hosts the editor in its own focus clip, the whole field
    /// and a little more (102 pt for a 98 pt field, from 1 pt above its
    /// top), so it showed part of a seventh line, hid the last line and its
    /// caret, and lifted a single line 1 pt above where it is drawn at rest.
    /// The clip is made exactly the text's rectangle, whole lines tall, the
    /// editor at its top, scrolled by whole lines to the caret: the text
    /// lies where it is drawn, and the caret is always in view.
    func fitEditor(_ editor: NSText, in controlView: NSView) {
        guard let clip = editor.superview as? NSClipView, clip.superview === controlView else { return }
        let rect = Self.textRect(forBounds: controlView.bounds, font: font)
        let target = NSRect(x: clip.frame.minX, y: rect.minY, width: clip.frame.width, height: rect.height)
        if clip.frame != target { clip.frame = target }
        if editor.frame.minY != 0 { editor.setFrameOrigin(NSPoint(x: editor.frame.minX, y: 0)) }
        if let text = editor as? NSTextView { text.scrollRangeToVisible(text.selectedRange()) }
    }
}

/// The subtask entry's field (V-12): its editor's clip follows it as it
/// grows and shrinks with its text.
final class AtticSubtaskTextField: NSTextField {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if let editor = currentEditor(), let cell = cell as? AtticSubtaskTitleCell { cell.fitEditor(editor, in: self) }
    }
}

/// Typing stays in AppKit's undo manager. A newer Tasks step (such as
/// deleting an empty sibling) answers Undo before the older typing.
final class AtticSubtaskFieldEditor: NSTextView {
    var editing: AtticTitleEditing?
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard editing?.admitEdit?() != false else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }
    /// V-12: grown past its most lines, it scrolls to the insertion point
    /// by whole lines (its clip is whole lines tall).
    override func adjustScroll(_ newVisible: NSRect) -> NSRect {
        var rect = super.adjustScroll(newVisible)
        let line = AtticLineSnap.lineHeight(of: font ?? AtticTextStyle.rowTitle.nsFont)
        rect.origin.y = AtticLineSnap.offset(rect.origin.y - textContainerOrigin.y, line: line,
                                             limit: frame.height - rect.height - textContainerOrigin.y) + textContainerOrigin.y
        return rect
    }
    @objc func undo(_ sender: Any?) {
        guard !hasMarkedText(), editing?.admitEdit?() != false else { return }
        if editing?.pageUndo?(undoManager?.canUndo == true) != true { undoManager?.undo() }
    }
    @objc func redo(_ sender: Any?) {
        guard !hasMarkedText(), editing?.admitEdit?() != false else { return }
        if editing?.pageRedo?(undoManager?.canRedo == true) != true { undoManager?.redo() }
    }
    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.charactersIgnoringModifiers?.lowercased() == "z", flags == .command { undo(nil); return }
        if event.charactersIgnoringModifiers?.lowercased() == "z", flags == [.command, .shift] { redo(nil); return }
        super.keyDown(with: event)
    }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(undo(_:)) || menuItem.action == #selector(redo(_:)) { return editing != nil }
        return super.validateMenuItem(menuItem)
    }
}


