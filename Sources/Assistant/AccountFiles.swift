import Combine
import CryptoKit
import Foundation

struct PreviewAccountDocument: Codable {
    var version = 1
    let owner: String
    var resume = ""
    var job = ""
    var saveHistory = false
    var answers: [PreviewAnswerModel.Record] = []
}

enum PreviewFileError: Error { case invalid, unavailable }

// Separate from legacy Store. Hashed IDs cannot become paths; owner is checked on read.
struct PreviewAccountFiles {
    let root: URL
    static func localPreview() -> Self {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return Self(root: base.appendingPathComponent("AssistantAccountPreview/accounts", isDirectory: true))
    }
    func file(for owner: String) throws -> URL {
        guard !owner.isEmpty, owner.utf8.count <= 256 else { throw PreviewFileError.invalid }
        let name = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(name + ".json")
    }
    private func checkPath(_ file: URL) throws {
        // Reject existing symbolic links, including parent directories, before I/O.
        var part = file.standardizedFileURL
        while part.path != "/" {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: part.path),
               attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                // Foundation canonicalizes these system-owned macOS aliases back
                // to /var and /tmp even after resolvingSymlinksInPath().
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: part.path)
                let systemAlias = (part.path == "/var" && ["private/var", "/private/var"].contains(target)) ||
                    (part.path == "/tmp" && ["private/tmp", "/private/tmp"].contains(target))
                guard systemAlias else { throw PreviewFileError.invalid }
            }
            part.deleteLastPathComponent()
        }
    }
    func validate(_ document: PreviewAccountDocument, owner: String) throws {
        guard document.version == 1, document.owner == owner,
              document.resume.utf8.count <= 100_000, document.job.utf8.count <= 100_000,
              document.answers.count <= 20, document.saveHistory || document.answers.isEmpty,
              document.answers.allSatisfy({ !$0.question.isEmpty && $0.question.count <= 4000 && $0.text.utf8.count <= 32_768 })
        else { throw PreviewFileError.invalid }
    }
    func load(_ owner: String) throws -> PreviewAccountDocument {
        let url = try file(for: owner)
        try checkPath(url)
        guard FileManager.default.fileExists(atPath: url.path) else { return PreviewAccountDocument(owner: owner) }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= 1_200_000 else { throw PreviewFileError.invalid }
        let value = try JSONDecoder().decode(PreviewAccountDocument.self, from: Data(contentsOf: url))
        try validate(value, owner: owner)
        return value
    }
    func save(_ document: PreviewAccountDocument) throws {
        try validate(document, owner: document.owner)
        let url = try file(for: document.owner)
        try checkPath(url)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let data = try JSONEncoder().encode(document)
        guard data.count <= 1_200_000 else { throw PreviewFileError.invalid }
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@MainActor
final class PreviewAccountDataModel: ObservableObject {
    @Published var includeInAnswers = false
    private(set) var ownerKey: String?
    @Published var resume = ""
    @Published var job = ""
    @Published private(set) var saveHistory = false
    @Published private(set) var message: String?
    private let files: PreviewAccountFiles?
    private var document: PreviewAccountDocument?
    init(files: PreviewAccountFiles?) { self.files = files }

    func attach(_ owner: String) -> [PreviewAnswerModel.Record] {
        detach()
        ownerKey = owner
        guard let files else { return [] }
        do {
            let value = try files.load(owner)
            document = value; resume = value.resume; job = value.job; saveHistory = value.saveHistory
            return value.answers
        } catch {
            // Do not overwrite unreadable data with an empty file or fall back to another owner.
            message = "Account files could not be opened. Existing files were left intact."
            return []
        }
    }
    func detach() { document = nil; ownerKey = nil; includeInAnswers = false; resume = ""; job = ""; saveHistory = false; message = nil }
    private func write(_ value: PreviewAccountDocument) -> Bool {
        guard let files else { return false }
        do { try files.save(value); document = value; message = "Saved on this Mac."; return true }
        catch { message = "Could not save account files. Check size limits and local folder access."; return false }
    }
    func saveProfile() {
        guard var value = document else { return }
        value.resume = resume; value.job = job
        _ = write(value)
    }
    func setHistory(_ enabled: Bool) {
        guard var value = document else { return }
        value.saveHistory = enabled
        if !enabled { value.answers = [] }
        if write(value) { saveHistory = enabled }
    }
    func completed(_ record: PreviewAnswerModel.Record) {
        guard var value = document, value.saveHistory else { return }
        value.answers.append(record)
        value.answers = Array(value.answers.suffix(20))
        _ = write(value)
    }
    func clearHistory() {
        guard var value = document else { return }
        value.answers = []; _ = write(value)
    }
    func importText(_ url: URL, intoResume: Bool) {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 100_000,
                  ["txt", "md"].contains(url.pathExtension.lowercased()) else { throw PreviewFileError.invalid }
            let text = try String(contentsOf: url, encoding: .utf8)
            if intoResume { resume = text } else { job = text }
            message = "Imported into the editor. Review and select Save profile."
        } catch { message = "Choose a UTF-8 .txt or .md file up to 100 KB." }
    }
}
