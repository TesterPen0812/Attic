import XCTest

/// Source scans for the content-scale rule (design/content-scale-cause.md, "bodies read values"):
/// the page folders name no model object, and the one quiet read of a stored value stays where the
/// lead allowed it (the Notes PR's departure, 29 Nov 23:10).
final class ContentScaleSourceScanTests: XCTestCase {
    private struct Line {
        let file: String   // path under the repository root
        let number: Int
        let code: String   // the line without its comment
    }

    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

    /// Every Swift line under `folder` (a path under the root), comments removed.
    private func lines(under folder: String, where keep: (String) -> Bool = { _ in true }) throws -> [Line] {
        let base = Self.root.appendingPathComponent(folder)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory), "harness: \(folder) exists")
        var files: [URL] = []
        if isDirectory.boolValue {
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" { files.append(url) }
        } else {
            files = [base]
        }
        var result: [Line] = []
        for url in files.sorted(by: { $0.path < $1.path }) {
            let name = String(url.path.dropFirst(Self.root.path.count + 1))
            guard keep(name) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for (offset, raw) in text.components(separatedBy: "\n").enumerated() {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*") { continue }
                // A trailing comment is dropped; a `//` inside a string literal (a URL) is rare
                // enough in these folders that dropping the tail only loses text, never code.
                let code = raw.range(of: " //").map { String(raw[..<$0.lowerBound]) } ?? raw
                result.append(Line(file: name, number: offset + 1, code: code))
            }
        }
        XCTAssertFalse(result.isEmpty, "harness: \(folder) has Swift lines")
        return result
    }

    private func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private func report(_ found: [Line]) -> String {
        found.prefix(40).map { "\($0.file):\($0.number): \($0.code.trimmingCharacters(in: .whitespaces))" }.joined(separator: "\n")
            + (found.count > 40 ? "\n… and \(found.count - 40) more" : "")
    }

    // MARK: - The quiet read stays where it was allowed

    /// `PersistentModel.getValue(forKey:)` returns a stored value without telling Observation.
    /// Allowed in two places only: `NoteItem`'s `stored…Unobserved` getters (the large fields a
    /// note record leaves out) and the workspace token's guard fingerprint.
    func testTheQuietReadIsOnlyInNoteItemsGettersAndTheWorkspaceTokensFingerprint() throws {
        let all = try lines(under: "Attic").filter { $0.code.contains("getValue(forKey:") }
        let noteItem = all.filter { $0.file == "Attic/Models/NoteItem.swift" }
        let token = all.filter { $0.file == "Attic/Workspace/WorkspaceModelToken.swift" }
        let elsewhere = all.filter { $0.file != "Attic/Models/NoteItem.swift" && $0.file != "Attic/Workspace/WorkspaceModelToken.swift" }
        XCTAssertTrue(elsewhere.isEmpty, "a quiet read outside the two allowed places (needs the lead's ruling):\n" + report(elsewhere))
        XCTAssertFalse(noteItem.isEmpty, "harness: NoteItem's quiet getters were found")
        let getter = #"^\s*var stored\w+Unobserved: [\w?]+ \{ getValue\(forKey: \\\.\w+\) \}\s*$"#
        let odd = noteItem.filter { !matches(getter, $0.code) }
        XCTAssertTrue(odd.isEmpty, "a quiet read in NoteItem.swift that is not a `stored…Unobserved` getter:\n" + report(odd))
        XCTAssertEqual(token.count, 1, "WorkspaceModelToken.swift has one quiet read, its fingerprint's:\n" + report(token))
        XCTAssertTrue(token.allSatisfy { matches(#"^\s*let value = model\.getValue\(forKey: keyPath\)\s*$"#, $0.code) },
                      "the workspace token's quiet read is the fingerprint's:\n" + report(token))
        // The fingerprint closure encloses it.
        let source = try String(contentsOf: Self.root.appendingPathComponent("Attic/Workspace/WorkspaceModelToken.swift"), encoding: .utf8)
        let rows = source.components(separatedBy: "\n")
        if let line = token.first {
            let above = rows[..<(line.number - 1)].reversed().first { $0.contains(" = { ") || $0.contains("func ") }
            XCTAssertEqual(above?.trimmingCharacters(in: .whitespaces), "fingerprint = { model in",
                           "the workspace token's quiet read moved out of the fingerprint closure")
        }
    }

    /// The `stored…Unobserved` getters are read by `StoredNoteDocument` and nothing else.
    func testTheQuietGettersAreUsedOnlyByStoredNoteDocument() throws {
        let uses = try lines(under: "Attic").filter { matches(#"\bstored\w+Unobserved\b"#, $0.code) }
        let outside = uses.filter { $0.file != "Attic/Models/NoteItem.swift" && $0.file != "Attic/Models/NoteRecord.swift" }
        XCTAssertTrue(outside.isEmpty, "a quiet getter used outside StoredNoteDocument:\n" + report(outside))
        let record = try String(contentsOf: Self.root.appendingPathComponent("Attic/Models/NoteRecord.swift"), encoding: .utf8)
            .components(separatedBy: "\n")
        let start = try XCTUnwrap(record.firstIndex { $0.hasPrefix("struct StoredNoteDocument") }, "harness: StoredNoteDocument is declared")
        let end = try XCTUnwrap(record[start...].firstIndex { $0 == "}" }, "harness: StoredNoteDocument ends")
        let stray = uses.filter { $0.file == "Attic/Models/NoteRecord.swift" && !(start + 1...end + 1).contains($0.number) }
        XCTAssertTrue(stray.isEmpty, "a quiet getter used in NoteRecord.swift outside StoredNoteDocument:\n" + report(stray))
        XCTAssertFalse(uses.filter { $0.file == "Attic/Models/NoteRecord.swift" }.isEmpty, "harness: StoredNoteDocument reads the getters")
    }

    /// A `StoredNoteDocument` lives inside `NoteStore.withStoredDocument`'s closure: nothing
    /// stores one, returns one or hands one out.
    func testNothingKeepsOrReturnsAStoredNoteDocument() throws {
        let uses = try lines(under: "Attic").filter { matches(#"\bStoredNoteDocument\b"#, $0.code) }
        XCTAssertFalse(uses.isEmpty, "harness: StoredNoteDocument is used")
        let allowed = [
            #"^struct StoredNoteDocument \{$"#,                                   // its declaration
            #"^\s*func withStoredDocument<T>\(forID id: UUID, _ read: \(StoredNoteDocument\) -> T\) -> T\? \{$"#,
            #"^\s*return read\(StoredNoteDocument\(note\)\)$"#,                   // made for the closure only
            #"^\s*(private |static )*(func \w+|init)\(.*\bstored: StoredNoteDocument[,)].*\{$"#,   // a parameter of a call made inside the closure
        ]
        let odd = uses.filter { line in !allowed.contains { matches($0, line.code) } }
        XCTAssertTrue(odd.isEmpty, "a StoredNoteDocument outside the closure's reach:\n" + report(odd))
        let kept = uses.filter { matches(#"->\s*\[?StoredNoteDocument|(let|var) \w+: \[?StoredNoteDocument|StoredNoteDocument\?"#, $0.code)
            && !matches(#"\(StoredNoteDocument\) -> T"#, $0.code) }
        XCTAssertTrue(kept.isEmpty, "a StoredNoteDocument is stored or returned:\n" + report(kept))
        // No caller's closure hands the value itself back.
        let callers = try lines(under: "Attic").filter { $0.code.contains("withStoredDocument(forID:") && !$0.code.contains("func withStoredDocument") }
        XCTAssertFalse(callers.isEmpty, "harness: withStoredDocument has callers")
        let leaking = callers.filter { matches(#"\{\s*(\$0|stored)\s*\}"#, $0.code) }
        XCTAssertTrue(leaking.isEmpty, "a withStoredDocument closure returns the stored document itself:\n" + report(leaking))
    }

    // MARK: - The page folders name no model object

    /// The files a page's views and page model live in. Previews seed their own stores.
    private func pageLines() throws -> [Line] {
        var result = try lines(under: "Attic/Tasks") { !$0.contains("Preview") }
        result += try lines(under: "Attic/Calendar/UI")
        result += try lines(under: "Attic/Views/Panel/Pages")
        for file in ["TaskNotePage.swift", "TaskNotePageModel.swift", "TaskNoteRoute.swift"] {
            result += try lines(under: "Attic/TaskNote/" + file)
        }
        return result
    }

    /// No page file names a model type, makes a `ModelContext` or fetches: a body that reads a
    /// model object keeps every generation of it (the cause), and nothing in the text tells a
    /// body's reach from a handler's, so none of it is there at all.
    func testThePageFilesNameNoModelTypeContextOrFetch() throws {
        let found = try pageLines().filter {
            matches(#"\b(TaskItem|NoteItem)\b|\bModelContext\(|\bFetchDescriptor\b"#, $0.code)
        }
        XCTAssertTrue(found.isEmpty, "page files name a model type, a context or a fetch (\(found.count)):\n" + report(found))
    }

    /// No page file calls a store member that hands out task objects: the lists, a task by id,
    /// its family, the Done log. Pages read `TaskRecord`s and write by id.
    func testThePageFilesCallNoStoreMemberThatHandsOutTaskObjects() throws {
        let members = ["task\\(withID:", "listedTask\\(withID:", "listedTasks\\(withIDs:", "subtasks\\(of:", "parent\\(of:",
                       "snapshot\\(for:", "doneTodayTasks\\(", "orderedTasks\\(for:", "orderGroup\\(of:", "moveTargets\\(forSubtask:",
                       "doneLog\\(\\)", "doneLogTasks\\(withIDs:", "doneLogSubtasks\\(of", "doneLogFamilies\\(ofParents:",
                       "indexedDoneLogPage\\(", "readDoneLogSubtasks\\(of", "readListedSubtasks\\(of:", "deletedFamily\\(rootID:",
                       "hasSubtasks\\(", "openItemSearchCount\\(", "attachmentOwnerID\\(for:", "note\\(withID:", "notes\\b(?!\\.)"]
        // On a store only: `TasksTabOrder.parent(of:in:)` is the page's own.
        let pattern = "([sS]tore|\\btasks)\\.(" + members.joined(separator: "|") + ")|\\b(store|taskStore|tasks)\\.tasks\\b"
        let found = try pageLines().filter { matches(pattern, $0.code) }
        XCTAssertTrue(found.isEmpty, "page files call a store member that hands out task objects (\(found.count)):\n" + report(found))
    }
}
