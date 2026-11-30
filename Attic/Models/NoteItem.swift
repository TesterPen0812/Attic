import Foundation
import SwiftData
import CryptoKit

@Model
final class NoteItem {
    // CloudKit can't enforce SwiftData uniqueness. UUID generation plus the
    // NoteStore refresh deduplication keep the app-level identity stable.
    var id: UUID = UUID()
    /// Both endpoints bump when association or task lifecycle changes.
    var associationGeneration: Int64 = 0
    var title: String = ""
    var body: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// Soft deletion (Recently Deleted). Attachments stay keyed by `noteID`
    /// and are left untouched, so a restore brings them back with the note.
    var deletedAt: Date? = nil
    /// Only rows newly hidden by one whole-item deletion share this ID.
    var deletionGroupID: UUID? = nil
    /// The attachment ids the note held when it was deleted (sorted,
    /// space-separated; empty for none), written to every replica, so the
    /// purge removes exactly that family and never a row that arrived later.
    /// nil while the note is live, and for a note deleted before this was
    /// recorded, which the purge keeps rather than guess.
    var deletedAttachmentIDsRaw: String? = nil
    /// Normalised tags (see `AtticTag`), space-separated and sorted.
    var tagsRaw: String = ""
    /// Pinned to the top of All notes ("Pin to Top", Phase 2); nil when not
    /// pinned. Metadata, like tags: pinning never moves the note in the
    /// newest-first order or changes its revision, on every replica.
    var pinnedAt: Date? = nil

    /// Durable, unacknowledged outside-edit attribution. Local typing does not clear it.
    var externalEditorName: String? = nil
    var externalEditedAt: Date? = nil

    // MARK: Phase 2 note format (`attic.note/1`, see `NoteDocument`)
    //
    // All defaulted or optional, no uniqueness (CloudKit rules). A note with
    // Persisted format zero identifies historical rows for the one-time removal.
    // Keep that storage default so schema upgrades do not relabel old rows.
    // From format 1 on, `content` is the truth and `title`, `body` and
    // `plainText` are derived from it on every save, on every replica.

    /// The stored document. Kept byte for byte
    /// when this build can only read it (a newer format).
    @Attribute(.externalStorage, originalName: "content") private var contentStorage: Data? = nil
    var content: Data? {
        get { contentStorage }
        set {
            contentFingerprint = Self.fingerprint(newValue)
            contentStorage = newValue
        }
    }
    /// Optional for existing stores. Guard legacy rows by their real bytes;
    /// every new write updates this scalar alongside the document.
    var contentFingerprint: String? = nil
    nonisolated static func fingerprint(_ content: Data?) -> String {
        content.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "nil"
    }
    /// Typed patches already validated these bytes and their scalar digest.
    /// Preserve even a legacy nil digest without hashing the bytes on main.
    func copyStoredContent(from source: NoteItem) {
        contentStorage = source.contentStorage
        contentFingerprint = source.contentFingerprint
    }
    func installPreparedContent(_ projection: PreparedNoteDocument) {
        contentStorage = projection.content
        contentFingerprint = projection.contentFingerprint
    }
    /// 0 historical format (purged once), 1 `attic.note/1`, higher = written by a newer Attic.
    var contentFormat: Int = 0
    /// Derived search and agent text (title, then one line per block).
    var plainText: String = ""
    /// Revision-matched library facts, written with document bytes on every replica.
    var imageCount: Int = 0
    var fileCount: Int = 0
    var firstFileName: String? = nil
    /// This note is that task's page (phase 3); nil for ordinary notes.
    var taskID: UUID? = nil
    /// +1 per content save (ordering).
    var revision: Int64 = 0
    /// A new random value per content save: "unchanged since an agent read
    /// it" is exact even across divergent replicas. nil until the first
    /// save that records one.
    var revisionID: UUID? = nil

    init(
        id: UUID = UUID(),
        title: String = "",
        body: String = "",
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        #if os(macOS)
        let document = NoteDocument(blocks: [.text(title)] + body.components(separatedBy: "\n").map { .text($0) })
        do { self.content = try NoteContentCodec.encode(document) }
        catch { preconditionFailure("Plain-text note encoding failed") }
        self.contentFormat = NoteDocument.currentFormat
        self.plainText = NoteTextExport.plainText(document)
        #endif
    }

    /// The recorded attachment family, or nil when none was recorded or
    /// the record can't be read.
    var deletedAttachmentIDs: Set<UUID>? {
        guard let deletedAttachmentIDsRaw else { return nil }
        let tokens = deletedAttachmentIDsRaw.split(separator: " ")
        let ids = tokens.compactMap { UUID(uuidString: String($0)) }
        return ids.count == tokens.count ? Set(ids) : nil
    }

    var tags: [String] {
        get { AtticTag.decode(tagsRaw) }
        set { tagsRaw = AtticTag.encode(newValue) }
    }

    var isPinned: Bool { pinnedAt != nil }

    /// Stored in the new format (editable or not): the new editor owns it.
    var usesDocumentFormat: Bool { contentFormat >= 1 }

    /// The token agents read and must send back with a write.
    var revisionToken: String { revisionID?.uuidString ?? NoteItem.initialRevisionToken }

    static let initialRevisionToken = "initial"
}

// MARK: Reads that tell Observation nothing

/// The stored values of the fields a row summary and a search excerpt need, read through
/// `PersistentModel.getValue(forKey:)`: the same stored value the ordinary getter returns, without
/// the `access(keyPath:)` call that registers the reader. For `StoredNoteDocument` only (see
/// `NoteRecord.swift`); everything else reads a `NoteRecord`.
extension NoteItem {
    var storedRevisionIDUnobserved: UUID? { getValue(forKey: \.revisionID) }
    var storedContentFingerprintUnobserved: String? { getValue(forKey: \.contentFingerprint) }
    var storedContentFormatUnobserved: Int { getValue(forKey: \.contentFormat) }
    var storedContentUnobserved: Data? { getValue(forKey: \.contentStorage) }
    var storedPlainTextUnobserved: String { getValue(forKey: \.plainText) }
    var storedImageCountUnobserved: Int { getValue(forKey: \.imageCount) }
    var storedFileCountUnobserved: Int { getValue(forKey: \.fileCount) }
    var storedFirstFileNameUnobserved: String? { getValue(forKey: \.firstFileName) }
}

#if DEBUG
extension NoteItem {
    /// Test seam (content-scale guards): every persisted key path, taken from the schema so a new
    /// property is never missed, each with its own value type. Never used to read a value.
    @MainActor static let observedKeyPathsForTesting: [any NoteItemObservedPath] = schemaMetadata.compactMap { meta in
        Mirror(reflecting: meta).children.compactMap { $0.value as? any NoteItemObservedPath }.first
    }
    /// Test seam: tells every observer of this instance, on every persisted key path, that it
    /// changed, while changing nothing. A body or tracking scope that read this object runs again.
    @MainActor func pokeObserversForTesting() {
        for path in Self.observedKeyPathsForTesting { path.pokeObservers(of: self) }
    }
}
/// Test seam: a key path of `NoteItem` that can tell the observers of its own property.
protocol NoteItemObservedPath {
    @MainActor func pokeObservers(of model: NoteItem)
}
extension KeyPath: NoteItemObservedPath where Root == NoteItem {
    @MainActor func pokeObservers(of model: NoteItem) { model.withMutation(keyPath: self) {} }
}
#endif
