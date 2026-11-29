import Foundation
import SwiftData
import UniformTypeIdentifiers

@Model
final class NoteAttachment {
    var id: UUID = UUID()
    var noteID: UUID = UUID()
    var originalFilename: String = ""
    var contentTypeIdentifier: String = UTType.data.identifier
    var byteCount: Int64 = 0
    var sortIndex: Int64 = 0
    /// Retired storage columns retained for additive schema compatibility; never read or written by the editor.
    var inlineOffset: Int? = nil
    var displayWidth: Double? = nil
    var displayHeight: Double? = nil
    var contentDigest: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    /// Removed on its own and kept in Recently Deleted for 30 days (its bytes
    /// and file stay). nil while the attachment is shown.
    var deletedAt: Date? = nil
    @Attribute(.externalStorage, originalName: "payload") private var payloadStorage: Data? = nil
    var payload: Data? {
        get { WorkspacePayloadAccess.note("attachment", model: self); return payloadStorage }
        set { payloadFingerprint = WorkspaceModelFields.digest(newValue); payloadStorage = newValue }
    }
    var payloadFingerprint: String? = nil

    /// Query storage presence without touching the external payload getter.
    @MainActor static func missingPayloadIDs(among ids: Set<UUID>, in context: ModelContext) throws -> Set<UUID> {
        let ids = Array(ids)
        var request = FetchDescriptor<NoteAttachment>(predicate: #Predicate {
            ids.contains($0.id) && $0.payloadStorage == nil
        })
        request.propertiesToFetch = [\.id]
        return Set(try context.fetch(request).map(\.id))
    }

    init(
        id: UUID = UUID(),
        noteID: UUID,
        originalFilename: String,
        contentTypeIdentifier: String = UTType.data.identifier,
        byteCount: Int64,
        sortIndex: Int64,
        contentDigest: String,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        payload: Data? = nil
    ) {
        self.id = id
        self.noteID = noteID
        self.originalFilename = originalFilename
        self.contentTypeIdentifier = contentTypeIdentifier
        self.byteCount = byteCount
        self.sortIndex = sortIndex
        self.contentDigest = contentDigest
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.payload = payload
    }

    var contentType: UTType {
        UTType(contentTypeIdentifier) ?? .data
    }

    var isImage: Bool {
        contentType.conforms(to: .image)
    }
}

struct AttachmentFileReference: Sendable, Equatable {
    let id: UUID
    let digest: String
    let filename: String
    let byteCount: Int64?
    let payload: Data?

    init(_ attachment: NoteAttachment, includePayload: Bool = true) {
        id = attachment.id
        digest = attachment.contentDigest
        filename = attachment.originalFilename
        byteCount = attachment.byteCount
        payload = includePayload ? attachment.payload : nil
    }

    init(id: UUID, digest: String, filename: String, byteCount: Int64? = nil, payload: Data?) {
        self.id = id
        self.digest = digest
        self.filename = filename
        self.byteCount = byteCount
        self.payload = payload
    }
}

struct ImportedAttachment: Sendable {
    let id: UUID
    let filename: String
    let contentTypeIdentifier: String
    let byteCount: Int64
    let sortIndex: Int64
    let digest: String
    let createdAt: Date
    /// Nil when the importer was asked not to read the file back.
    let payload: Data?
}

struct AttachmentReconciliationFailure: Sendable, Equatable {
    let attachmentID: UUID
    let message: String
}

struct AttachmentReconciliationReport: Sendable, Equatable {
    let needsMaterialization: [AttachmentFileReference]
    let failures: [AttachmentReconciliationFailure]
}

enum AttachmentLimits {
    static let maxBytesPerAttachment: Int64 = 15 * 1024 * 1024
    static let maxBytesPerNote: Int64 = 100 * 1024 * 1024
    static let maxAttachmentsPerNote = 20
    static let maxFilenameUTF8Bytes = 512

    /// A size as people read it (AUDIT-N-15): "18 MB", "15.1 MB", "640 KB".
    /// Counted in 1,024s like the limits, rounded up so a file just over a
    /// limit never reads as the limit, and the same in every locale.
    static func sizeText(_ bytes: Int64) -> String {
        let bytes = Double(max(bytes, 0))
        guard bytes >= 1_048_576 else { return "\(max(1, Int((bytes / 1_024).rounded(.up)))) KB" }
        let tenths = Int((bytes * 10 / 1_048_576).rounded(.up))
        return tenths % 10 == 0 ? "\(tenths / 10) MB" : "\(tenths / 10).\(tenths % 10) MB"
    }

    static func cappedByteCount<S: Sequence>(_ byteCounts: S) -> Int64 where S.Element == Int64 {
        byteCounts.reduce(Int64.zero) { total, byteCount in
            let validByteCount = max(byteCount, 0)
            guard total < maxBytesPerNote else { return maxBytesPerNote }
            return total > maxBytesPerNote - validByteCount
                ? maxBytesPerNote
                : total + validByteCount
        }
    }

    static func nextSortIndex(after highest: Int64?, adding count: Int) -> Int64? {
        guard count >= 0 else { return nil }
        guard count > 0 else { return highest ?? 0 }
        guard let highest else { return 0 }
        let added = Int64(count)
        guard highest <= Int64.max - added else { return nil }
        return highest + 1
    }

    static func canAssignSortIndexes(startingAt base: Int64, count: Int) -> Bool {
        guard base >= 0, count >= 0 else { return false }
        guard count > 0 else { return true }
        return base <= Int64.max - Int64(count - 1)
    }
}

#if DEBUG
extension NoteAttachment {
    /// Test seam (content-scale guards): every persisted key path, taken from the schema so a new
    /// property is never missed, each with its own value type. Never used to read a value.
    @MainActor static let observedKeyPathsForTesting: [any NoteAttachmentObservedPath] = schemaMetadata.compactMap { meta in
        Mirror(reflecting: meta).children.compactMap { $0.value as? any NoteAttachmentObservedPath }.first
    }
    /// Test seam: tells every observer of this instance, on every persisted key path, that it
    /// changed, while changing nothing. A body or tracking scope that read this object runs again.
    @MainActor func pokeObserversForTesting() {
        for path in Self.observedKeyPathsForTesting { path.pokeObservers(of: self) }
    }
}
/// Test seam: a key path of `NoteAttachment` that can tell the observers of its own property.
protocol NoteAttachmentObservedPath {
    @MainActor func pokeObservers(of model: NoteAttachment)
}
extension KeyPath: NoteAttachmentObservedPath where Root == NoteAttachment {
    @MainActor func pokeObservers(of model: NoteAttachment) { model.withMutation(keyPath: self) {} }
}
#endif
