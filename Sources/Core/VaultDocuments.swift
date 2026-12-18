import Foundation
import UniformTypeIdentifiers

/// A file kept in The Vault: a passport scan, an insurance PDF, a page of recovery codes. Only its
/// name and size are in The Vault's main file; the contents are sealed in a file of their own
/// (see Vault.sealDocument), readable only while The Vault is unlocked.
struct VaultDocument: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    /// The file's type (a UTI like "com.adobe.pdf"), for its icon and for Quick Look.
    var type: String
    var size: Int
    var notes = ""
    var added = Date()

    var utType: UTType? { UTType(type) }
    var isImage: Bool { utType?.conforms(to: .image) ?? false }
    var isPDF: Bool { utType?.conforms(to: .pdf) ?? false }
}

enum VaultDocuments {
    enum Problem: Error, Equatable { case locked, tooLarge, unreadable, couldNotSave }

    /// Big enough for a scan or a long PDF; much bigger and it's a video, better kept elsewhere.
    static let largest = 50 * 1024 * 1024

    static func all() -> [VaultDocument] { (Vault.read().documents ?? []).sorted { $0.added > $1.added } }

    /// Seals a copy of the file in The Vault. The original is left exactly where it was: you're told
    /// you can delete it, but Ufolio never deletes your files for you.
    static func add(contentsOf file: URL, notes: String = "") throws -> VaultDocument {
        guard Vault.isSetUp, !Vault.isLocked else { throw Problem.locked }
        // Turned down before it's read: a film was read whole into memory (off a network drive, where it can't be
        // mapped) only to be refused.
        if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > largest { throw Problem.tooLarge }
        let data: Data
        do { data = try Data(contentsOf: file, options: .mappedIfSafe) } catch { throw Problem.unreadable }
        let type = (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType?.identifier
            ?? UTType(filenameExtension: file.pathExtension)?.identifier ?? UTType.data.identifier
        return try add(data, name: file.lastPathComponent, type: type, notes: notes)
    }

    static func add(_ data: Data, name: String, type: String, notes: String = "") throws -> VaultDocument {
        guard Vault.isSetUp, !Vault.isLocked else { throw Problem.locked }
        guard data.count <= largest else { throw Problem.tooLarge }
        let document = VaultDocument(name: name, type: type, size: data.count, notes: notes)
        guard Vault.sealDocument(data, id: document.id) else { throw Problem.couldNotSave }
        let listed = Vault.update { contents in
            var list = contents.documents ?? []
            list.append(document)
            contents.documents = list
        }
        guard listed else {
            Vault.destroyDocument(document.id)
            throw Problem.couldNotSave
        }
        return document
    }

    /// The document's contents (nil while The Vault is locked).
    static func contents(of document: VaultDocument) -> Data? { Vault.openDocument(document.id) }

    /// Renames it or changes its notes (the contents stay as they are).
    @discardableResult
    static func update(_ document: VaultDocument) -> Bool {
        Vault.update { contents in
            guard let i = contents.documents?.firstIndex(where: { $0.id == document.id }) else { return }
            contents.documents?[i] = document
        }
    }

    /// Removes it from the list first, then destroys its contents: a crash between the two leaves an
    /// unlisted sealed file (removed by Vault.tidyDocuments the next time The Vault opens), never a listed document that won't open.
    @discardableResult
    static func delete(_ id: UUID) -> Bool {
        guard Vault.update({ $0.documents?.removeAll { $0.id == id } }) else { return false }
        Vault.destroyDocument(id)
        return true
    }
}
