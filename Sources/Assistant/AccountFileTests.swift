import Foundation

@MainActor
private final class FileAccountService: PreviewAccountService {
    func load(_ persona: PreviewPersona) async throws -> PreviewAccountSnapshot { AccountPreviewTests.sample(persona) }
}

@MainActor
enum AccountFileTests {
    static func run() async -> Int32 {
        var total = 0, failures = 0
        func check(_ value: Bool, _ name: String) {
            total += 1
            if !value { failures += 1; print("FAIL: \(name)") }
        }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("assistant-files-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = PreviewAccountFiles(root: root)
        let model = PreviewAccountDataModel(files: files)
        do {
            let initial = model.attach("alice")
            check(initial.isEmpty && !model.saveHistory && model.resume.isEmpty, "new account starts empty with history off")
            model.resume = "Alice resume"; model.job = "Alice job"; model.saveProfile()
            let alice = try files.load("alice")
            check(alice.resume == "Alice resume" && alice.job == "Alice job", "explicit profile save round trips")
            model.completed(.init(question: "Unsaved", text: "Private response"))
            check(try files.load("alice").answers.isEmpty, "default does not persist responses")
            model.setHistory(true)
            for index in 0..<24 { model.completed(.init(question: "Q\(index)", text: "A\(index)")) }
            let saved = try files.load("alice")
            check(saved.answers.count == 20 && saved.answers.first?.question == "Q4", "persisted history capped at twenty")
            _ = model.attach("bob")
            check(model.resume.isEmpty && model.job.isEmpty && !model.saveHistory, "Bob cannot see Alice profile or setting")
            model.resume = "Bob resume"; model.saveProfile()
            let restored = model.attach("alice")
            check(model.resume == "Alice resume" && restored.count == 20 && model.saveHistory, "returning account restores own files")
            model.clearHistory()
            check(try files.load("alice").answers.isEmpty && files.load("alice").resume == "Alice resume", "clear saved history preserves profile")
            model.completed(.init(question: "Q", text: "A")); model.setHistory(false)
            let disabled = try files.load("alice")
            check(!disabled.saveHistory && disabled.answers.isEmpty, "disable history removes saved responses")
            model.detach()
            check(model.resume.isEmpty && model.job.isEmpty && !model.saveHistory, "detach clears private memory")
            let attributes = try FileManager.default.attributesOfItem(atPath: files.file(for: "alice").path)
            check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "account file is owner read-write only")
            check(try files.file(for: "../../alice").deletingLastPathComponent().path == root.path, "identity cannot escape account folder")
            var oversized = alice; oversized.resume = String(repeating: "x", count: 100_001)
            do { try files.save(oversized); check(false, "oversized profile rejected") }
            catch { check(true, "oversized profile rejected") }
            let aliceURL = try files.file(for: "alice")
            var wrong = PreviewAccountDocument(owner: "bob"); wrong.resume = "Other owner"
            try JSONEncoder().encode(wrong).write(to: aliceURL)
            let rejected = model.attach("alice")
            check(rejected.isEmpty && model.resume.isEmpty && model.message != nil, "owner mismatch fails closed")
            model.resume = "Do not overwrite"; model.saveProfile()
            check(try JSONDecoder().decode(PreviewAccountDocument.self, from: Data(contentsOf: aliceURL)).owner == "bob", "unreadable account is never overwritten")
            try Data("broken json".utf8).write(to: aliceURL)
            _ = model.attach("alice")
            check(model.message != nil && model.resume.isEmpty, "corrupt files do not leak prior account memory")
            try FileManager.default.removeItem(at: aliceURL)
            let outside = root.appendingPathComponent("outside.txt")
            try Data("outside".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(at: aliceURL, withDestinationURL: outside)
            do { _ = try files.load("alice"); check(false, "symlink file rejected") }
            catch { check(true, "symlink file rejected") }
            do { try files.save(alice); check(false, "symlink write rejected") }
            catch { check(true, "symlink write rejected") }
            try FileManager.default.removeItem(at: aliceURL)
            model.importText(outside, intoResume: true)
            check(model.resume == "outside", "chosen text imports into editor")
            check(try files.load("alice").resume.isEmpty, "import does not save or overwrite automatically")

            let account = AccountPreviewModel(service: FileAccountService(), files: files)
            await account.signIn(.alice)
            account.accountData.resume = "Scoped Alice"; account.accountData.saveProfile()
            account.accountData.setHistory(true)
            account.accountData.completed(.init(question: "Saved question", text: "Saved answer"))
            await account.logout()
            check(account.answers.answerCount == 0 && account.accountData.resume.isEmpty, "logout clears account models")
            await account.signIn(.bob)
            check(account.accountData.resume == "Bob resume" && account.answers.answerCount == 0, "account switch loads only Bob data")
            await account.signIn(.alice)
            check(account.accountData.resume == "Scoped Alice" && account.answers.displayedCard?.text == "Saved answer", "signin restores opted-in completed history")
            account.answers.clear()
            check(try files.load("alice").answers.isEmpty, "workspace clear removes persisted history")
            await account.logout()
        } catch { check(false, "account file fixture: unexpected local failure") }
        print("Account files: \(total - failures)/\(total) checks passed")
        return failures == 0 ? 0 : 1
    }
}
