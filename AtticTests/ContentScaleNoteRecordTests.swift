import CryptoKit
import Observation
import SwiftData
import XCTest
@testable import Attic

/// The note store's value records (`NoteRecord`) and the one read of a note's stored document that
/// tells Observation nothing (`NoteStore.withStoredDocument`). Views read these instead of
/// `NoteItem`s (design/content-scale-cause.md), so two things must hold: a record equals its
/// presented row at every publish, and the quiet read really registers no observer.
@MainActor
final class ContentScaleNoteRecordTests: XCTestCase {
    private final class Switch { var on = false }
    private final class Told: @unchecked Sendable { var value = false }
    private struct Refused: Error {}

    private func makeStore(failing: Switch = Switch()) throws -> NoteStore {
        try makeTestNoteStore(persist: { context in
            if failing.on { throw Refused() }
            try context.save()
        }, attachmentFileStore: makeTestAttachmentFileStore())
    }

    private func create(_ store: NoteStore, _ title: String, _ body: String = "Body", tags: [String] = []) throws -> UUID {
        guard case let .success((id, _)) = store.createDocumentNote(
            id: UUID(), document: NoteDocument(blocks: [.text(title), .text(body)]), tags: tags) else {
            throw Refused()
        }
        return id
    }

    /// The read the library's rows make of a note's document registers nothing, while the ordinary
    /// getters of the same fields do (the control: without it this test would pass on a seam that
    /// tells nobody).
    func testTheStoredDocumentReadTellsObservationNothingAndTheOrdinaryReadIsTold() throws {
        let store = try makeStore()
        let id = try create(store, "Quiet", "Read me")
        let note = try XCTUnwrap(store.note(withID: id))

        let tracked = Told()
        let ordinary = withObservationTracking {
            (note.revisionID, note.content, note.plainText, note.imageCount, note.fileCount, note.firstFileName,
             note.contentFingerprint, note.usesDocumentFormat)
        } onChange: { tracked.value = true }
        note.pokeObserversForTesting()
        XCTAssertTrue(tracked.value, "control: an ordinary read of the note is told of a change")

        let quiet = Told()
        let stored = try XCTUnwrap(withObservationTracking {
            store.withStoredDocument(forID: id) {
                ($0.revisionID, $0.content, $0.plainText, $0.imageCount, $0.fileCount, $0.firstFileName,
                 $0.contentFingerprint, $0.usesDocumentFormat)
            }
        } onChange: { quiet.value = true })
        note.pokeObserversForTesting()
        XCTAssertFalse(quiet.value, "the stored-document read registered an observer")

        XCTAssertEqual(stored.0, ordinary.0); XCTAssertEqual(stored.1, ordinary.1); XCTAssertEqual(stored.2, ordinary.2)
        XCTAssertEqual(stored.3, ordinary.3); XCTAssertEqual(stored.4, ordinary.4); XCTAssertEqual(stored.5, ordinary.5)
        XCTAssertEqual(stored.6, ordinary.6); XCTAssertEqual(stored.7, ordinary.7)
        XCTAssertNotNil(stored.1, "harness: the note has a document")

        // The read is the object's value at this instant, not a copy made earlier.
        note.plainText = "Changed in place"
        note.imageCount = 4
        XCTAssertEqual(store.withStoredDocument(forID: id) { $0.plainText }, "Changed in place")
        XCTAssertEqual(store.withStoredDocument(forID: id) { $0.imageCount }, 4)
        print("CSREC quiet os=\(ProcessInfo.processInfo.operatingSystemVersionString) tracked=\(tracked.value) quiet=\(quiet.value)")
    }

    /// Reading records and the library's order tells Observation nothing either.
    func testRecordReadsTellObservationNothing() throws {
        let store = try makeStore()
        let ids = try (0..<6).map { try create(store, "Note \($0)", tags: ["t\($0 % 2)"]) }
        let told = Told()
        let read = withObservationTracking {
            (store.orderedRecords().map(\.title), ids.compactMap { store.record(withID: $0)?.tagsRaw }, store.tagCounts)
        } onChange: { told.value = true }
        XCTAssertEqual(read.0.count, ids.count)
        for note in store.notes { note.pokeObserversForTesting() }
        XCTAssertFalse(told.value, "a record read registered an observer on a note")
    }

    /// Every publish of the note list finds the records equal to the presented rows: after a create,
    /// an edit of each kind, a delete, a reload, a write from another context, and a refused save.
    func testRecordsEqualThePresentedRowsAtEveryPublish() throws {
        NoteStore.checksRecordsAtPublish = true
        defer { NoteStore.checksRecordsAtPublish = false }
        let failing = Switch()
        let store = try makeStore(failing: failing)
        var revisions: [UInt64] = []
        let subscription = store.$revision.sink { revisions.append($0) }
        defer { subscription.cancel() }

        var last = (passes: store.recordPassCount, perID: store.recordPerIDBuildCount, publishes: 0)
        func settled(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(store.recordCheckFailures, [], "\(step): a publish found a record that differs from its row", file: file, line: line)
            XCTAssertEqual(store.recordMismatches(), [], "\(step): the records differ from the presented rows", file: file, line: line)
            XCTAssertEqual(store.records.count, store.notes.count, "\(step)", file: file, line: line)
            let now = (passes: store.recordPassCount, perID: store.recordPerIDBuildCount, publishes: revisions.count)
            print("CSREC step=\(step) notes=\(store.notes.count) publishes=\(now.publishes - last.publishes) "
                  + "passes=\(now.passes - last.passes) perID=\(now.perID - last.perID)")
            last = now
        }

        let first = try create(store, "First", tags: ["a"])
        let second = try create(store, "Second")
        let third = try create(store, "Third", tags: ["b"])
        settled("create")
        XCTAssertEqual(Set(store.records.keys), [first, second, third])

        XCTAssertTrue(store.setTags(["a", "c"], for: try XCTUnwrap(store.note(withID: first))))
        settled("tags")
        XCTAssertEqual(store.record(withID: first)?.tags, ["a", "c"])

        XCTAssertTrue(store.setPinned(true, noteID: second))
        settled("pin")
        XCTAssertEqual(store.record(withID: second)?.isPinned, true)

        XCTAssertTrue(store.update(try XCTUnwrap(store.note(withID: third)), title: "Third, renamed"))
        settled("rename")
        XCTAssertEqual(store.record(withID: third)?.title, "Third, renamed")
        XCTAssertEqual(store.orderedRecords().map(\.id), store.orderedNotes().map(\.id))

        XCTAssertTrue(store.refresh())
        settled("reload")

        // A write from another context reaches the records with the reload that presents it.
        let other = ModelContext(store.container)
        for row in try other.fetch(FetchDescriptor<NoteItem>()) where row.id == first { row.title = "Written elsewhere" }
        try other.save()
        XCTAssertEqual(store.record(withID: first)?.title, "First", "the record is the presented row, not the stored one")
        XCTAssertTrue(store.refresh())
        settled("outside write")
        XCTAssertEqual(store.record(withID: first)?.title, "Written elsewhere")

        // A refused save: the shown values are the store's own after its rollback.
        failing.on = true
        XCTAssertFalse(store.setTags(["never"], for: try XCTUnwrap(store.note(withID: first))))
        failing.on = false
        settled("refused save")
        XCTAssertEqual(store.record(withID: first)?.tags, ["a", "c"])
        XCTAssertEqual(store.note(withID: first)?.tags, ["a", "c"])

        XCTAssertTrue(store.delete(try XCTUnwrap(store.note(withID: second))))
        settled("delete")
        XCTAssertNil(store.record(withID: second))
        XCTAssertEqual(Set(store.records.keys), [first, third])
    }

    // MARK: Per-save work: one record pass and one publish (PR 97 round 2, lead's ruling 30 Nov)

    /// Record passes and publishes of the note list across `body` alone.
    private func passesAndPublishes(_ store: NoteStore, _ body: () async throws -> Void) async rethrows -> (passes: Int, publishes: Int) {
        var publishes = 0
        let watch = store.$revision.dropFirst().sink { _ in publishes += 1 }
        defer { watch.cancel() }
        let passes = store.recordPassCount
        try await body()
        return (store.recordPassCount - passes, publishes)
    }

    /// A save that is not a plain commit reloads, and the reload rebuilds the records. The note list is
    /// published once, after the save is applied to the tag inventory; the reload does not publish a
    /// second time. A plain save is the control: no whole pass, one publish.
    func testANonPlainSaveBuildsTheRecordsOnceAndPublishesOnce() async throws {
        NoteStore.checksRecordsAtPublish = true
        defer { NoteStore.checksRecordsAtPublish = false }
        let store = try makeStore()
        let id = try create(store, "Kept")
        let gone = try create(store, "Deleted", tags: ["x"])

        let plain = try await passesAndPublishes(store) {
            XCTAssertTrue(store.setTags(["y"], for: try XCTUnwrap(store.note(withID: id))))
        }
        let reloadsBefore = store.fullNoteReloadCount
        let deleted = try await passesAndPublishes(store) {
            XCTAssertTrue(store.delete(try XCTUnwrap(store.note(withID: gone))))
        }
        print("CSREC per-save plain=\(plain) nonPlain=\(deleted) reloads=\(store.fullNoteReloadCount - reloadsBefore)")
        XCTAssertEqual(store.fullNoteReloadCount - reloadsBefore, 1, "harness: a delete is not a plain commit, so the save reloads")
        XCTAssertEqual(plain.passes, 0, "control: a plain save builds no whole record pass")
        XCTAssertEqual(plain.publishes, 1, "control: a plain save publishes once")
        XCTAssertEqual(deleted.passes, 1, "a non-plain save builds the records once")
        XCTAssertEqual(deleted.publishes, 1, "a non-plain save publishes the note list once")
        XCTAssertEqual(store.recordCheckFailures, [], "a publish found a record that differs from its row")
        XCTAssertEqual(store.recordMismatches(), [])
        XCTAssertNil(store.record(withID: gone))
        XCTAssertEqual(store.record(withID: id)?.tags, ["y"])
    }

    /// The same save when its reload fails: the records are built from the presented rows and the
    /// note list is still published once.
    func testANonPlainSaveWhoseReloadFailsStillPublishesOnce() async throws {
        NoteStore.checksRecordsAtPublish = true
        defer { NoteStore.checksRecordsAtPublish = false }
        let store = try makeStore()
        let id = try create(store, "Kept")
        let gone = try create(store, "Deleted")
        store.reloadFailures = 1
        let deleted = try await passesAndPublishes(store) {
            XCTAssertTrue(store.delete(try XCTUnwrap(store.note(withID: gone))))
        }
        print("CSREC per-save nonPlainReloadFailed=\(deleted)")
        XCTAssertEqual(store.reloadFailures, 0, "harness: the save's reload failed")
        XCTAssertEqual(deleted.passes, 1)
        XCTAssertEqual(deleted.publishes, 1)
        XCTAssertEqual(store.recordCheckFailures, [])
        XCTAssertEqual(store.recordMismatches(), [])
        XCTAssertNil(store.record(withID: gone))
        XCTAssertNotNil(store.record(withID: id))
    }

    /// A note whose one file placement has a stored row without its bytes, and the original file.
    private func storeWithAMissingFile() throws -> (store: NoteStore, noteID: UUID, attachmentID: UUID, source: URL) {
        let bytes = Data(repeating: 0x42, count: 4_096)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let noteID = UUID(), attachmentID = UUID()
        let source = try ownedTemporaryFile(named: "original.pdf", prefix: "ContentScaleImport")
        try bytes.write(to: source)
        let container = try PersistenceController.makeContainer(inMemory: true)
        let seed = ModelContext(container)
        let note = NoteItem(id: noteID, title: "Attached", body: "Attached", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        note.content = try NoteContentCodec.encode(NoteDocument(blocks: [.text("Attached"),
            .file(attachmentID: attachmentID, filename: "original.pdf", contentTypeIdentifier: "com.adobe.pdf",
                  byteCount: Int64(bytes.count))]))
        seed.insert(note)
        seed.insert(NoteAttachment(id: attachmentID, noteID: noteID, originalFilename: "original.pdf",
            contentTypeIdentifier: "com.adobe.pdf", byteCount: Int64(bytes.count), sortIndex: 0,
            contentDigest: digest, createdAt: Date(timeIntervalSince1970: 1_700_000_000), payload: nil))
        try seed.save()
        let store = NoteStore(container: container, attachmentFileStore: makeTestAttachmentFileStore())
        addTeardownBlock { [weak store] in await store?.waitForAttachmentReconciliation() }
        return (store, noteID, attachmentID, source)
    }

    /// Both import entries (Locate on a file row, Locate on a placement) commit in a separate context
    /// and then reload: the records are built once, from the reloaded rows, and published once. With
    /// the reload failing, the committed rows are presented instead, still once.
    func testAnImportBuildsTheRecordsOnceAndPublishesOnce() async throws {
        NoteStore.checksRecordsAtPublish = true
        defer { NoteStore.checksRecordsAtPublish = false }
        for entry in ["locateAttachment", "locatePlacement"] {
            for failingReload in [false, true] {
                let (store, noteID, attachmentID, source) = try storeWithAMissingFile()
                if failingReload { store.reloadFailures = 1 }
                var located = false
                let counted = try await passesAndPublishes(store) {
                    if entry == "locateAttachment" {
                        let shown = try XCTUnwrap(store.attachments(for: noteID).first { $0.id == attachmentID })
                        located = await store.locateAttachment(shown, at: source)
                    } else {
                        let load = try XCTUnwrap(store.loadDocument(noteID: noteID))
                        let block = try XCTUnwrap(load.content.document?.blocks.first { $0.attachmentID == attachmentID })
                        located = await store.locatePlacement(block, noteID: noteID, at: source) { true }
                    }
                }
                print("CSREC import entry=\(entry) failingReload=\(failingReload) located=\(located) counted=\(counted)")
                XCTAssertTrue(located, "\(entry) failingReload=\(failingReload): harness: the import committed")
                if failingReload { XCTAssertEqual(store.reloadFailures, 0, "\(entry): harness: the import's reload failed") }
                XCTAssertEqual(counted.passes, 1, "\(entry) failingReload=\(failingReload): an import builds the records once")
                XCTAssertEqual(counted.publishes, 1, "\(entry) failingReload=\(failingReload): an import publishes the note list once")
                XCTAssertEqual(store.recordCheckFailures, [], "\(entry) failingReload=\(failingReload)")
                XCTAssertEqual(store.recordMismatches(), [], "\(entry) failingReload=\(failingReload)")
            }
        }
    }
}
