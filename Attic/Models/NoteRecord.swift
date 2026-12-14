import Foundation

/// A presented note's small fields as a plain value (design/content-scale-cause.md, "bodies read
/// values"). `NoteStore` brings one up to date for every presented note before its revision moves,
/// and everything above the store reads these instead of the `NoteItem`.
///
/// Why: SwiftUI keeps, for each view body, every observable object that body has read until one of
/// them changes in place. A full reload swaps every `NoteItem` for a fresh one and never changes
/// the old ones, so a body that reads models pays for every generation it ever read, at every
/// evaluation. A value has nothing to register with.
///
/// The document (`content`), `body` and `plainText` are not here: they are large, and the few
/// readers that need them (a row's summary, a search excerpt, a card's estimate) ask the store by
/// id (`NoteStore.withStoredDocument`).
struct NoteRecord: Equatable, Sendable, Identifiable {
    let id: UUID
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let tagsRaw: String
    let pinnedAt: Date?
    let externalEditorName: String?
    let externalEditedAt: Date?
    let contentFingerprint: String?
    let contentFormat: Int
    let imageCount: Int
    let fileCount: Int
    let firstFileName: String?
    let taskID: UUID?
    let revision: Int64
    let revisionID: UUID?

    @MainActor
    init(_ note: NoteItem) {
        id = note.id
        title = note.title
        createdAt = note.createdAt
        updatedAt = note.updatedAt
        deletedAt = note.deletedAt
        tagsRaw = note.tagsRaw
        pinnedAt = note.pinnedAt
        externalEditorName = note.externalEditorName
        externalEditedAt = note.externalEditedAt
        contentFingerprint = note.contentFingerprint
        contentFormat = note.contentFormat
        imageCount = note.imageCount
        fileCount = note.fileCount
        firstFileName = note.firstFileName
        taskID = note.taskID
        revision = note.revision
        revisionID = note.revisionID
    }

    // The model's computed readers, under the same names, so call sites keep their spelling.
    var tags: [String] { AtticTag.decode(tagsRaw) }
    var isPinned: Bool { pinnedAt != nil }
    var usesDocumentFormat: Bool { contentFormat >= 1 }
    var revisionToken: String { revisionID?.uuidString ?? NoteItem.initialRevisionToken }
}

/// A shown file row's name and place, as a value (the presented `NoteAttachment`s, in their order).
struct NoteAttachmentName: Equatable, Sendable {
    let originalFilename: String
    let sortIndex: Int64
}

/// A note's stored document and what a row's summary takes from it, read as values without telling
/// Observation. Reach one through `NoteStore.withStoredDocument` only. Each getter reads the stored
/// value through `PersistentModel.getValue(forKey:)`, which registers no observer (pinned by
/// `ContentScaleNoteRecordTests`), so a view body may decode a row's summary when the row is first
/// drawn without holding on to the object.
///
/// Read the identity (`revisionID`) and what it identifies (the bytes, the text, the counts) from
/// the same value: they are the object's values at this instant, which a record is not.
@MainActor
struct StoredNoteDocument {
    fileprivate let note: NoteItem
    init(_ note: NoteItem) { self.note = note }

    var revisionID: UUID? { note.storedRevisionIDUnobserved }
    var contentFingerprint: String? { note.storedContentFingerprintUnobserved }
    var usesDocumentFormat: Bool { note.storedContentFormatUnobserved >= 1 }
    var content: Data? { note.storedContentUnobserved }
    var plainText: String { note.storedPlainTextUnobserved }
    var imageCount: Int { note.storedImageCountUnobserved }
    var fileCount: Int { note.storedFileCountUnobserved }
    var firstFileName: String? { note.storedFirstFileNameUnobserved }
}
