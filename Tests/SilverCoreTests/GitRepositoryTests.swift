import Foundation
import Testing
@testable import SilverCore

private struct Fixture {
    let url: URL
    let git: GitRepository
    static func make() async throws -> Fixture {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Silver Tests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await GitRepository.initialize(at: url)
        let git = GitRepository(url: url)
        _ = try await git.run(["config", "user.name", "Silver Tests"])
        _ = try await git.run(["config", "user.email", "tests@silver.local"])
        _ = try await git.run(["config", "commit.gpgsign", "false"])
        _ = try await git.run(["config", "core.hooksPath", "/dev/null"])
        return Fixture(url: url, git: git)
    }
    func write(_ path: String, _ text: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    func clean() { try? FileManager.default.removeItem(at: url) }
}

@Test func parseRenamesAndConflicts() {
    let files = GitParser.status("R  renamed file.swift\0old file.swift\0 M ünicode.txt\0?? new\nfile.txt\0UU conflict.txt\0")
    #expect(files.count == 4)
    #expect(files[0].path == "renamed file.swift")
    #expect(files[0].originalPath == "old file.swift")
    #expect(files[0].isStaged)
    #expect(files[1].hasUnstagedChanges)
    #expect(files[2].path == "new\nfile.txt")
    #expect(files[2].isUntracked)
    #expect(files[3].isConflicted)
}

@Test func initialCommitAndLiteralFilenames() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    var snapshot = try await f.git.load()
    #expect(snapshot.branch == "main")
    #expect(snapshot.commits.isEmpty)
    try f.write("[a]* notes.txt", "Hello\n")
    try f.write("another.txt", "Not staged\n")
    snapshot = try await f.git.load()
    let file = try #require(snapshot.files.first { $0.path == "[a]* notes.txt" })
    #expect(try await f.git.diff(file: file, staged: false).contains("+Hello"))
    try await f.git.stage(file)
    snapshot = try await f.git.load()
    #expect(snapshot.files.filter(\.isStaged).count == 1)
    try await f.git.unstage(try #require(snapshot.files.first { $0.isStaged }))
    #expect(try await f.git.load().files.allSatisfy { !$0.isStaged })
    try await f.git.stage(file)
    try await f.git.commit(summary: "Add initial notes", body: "Keep literal filenames intact.\n\nA second paragraph.")
    snapshot = try await f.git.load()
    let commit = try #require(snapshot.commits.first)
    #expect(commit.subject == "Add initial notes")
    #expect(commit.body == "Keep literal filenames intact.\n\nA second paragraph.")
    #expect(commit.parents.isEmpty)
    #expect(commit.author == "Silver Tests")
    #expect(snapshot.files.count == 1)
    let files = try await f.git.files(in: commit)
    #expect(files.map(\.path) == ["[a]* notes.txt"])
    #expect(try await f.git.diff(commit: commit).contains("+Hello"))
}

@Test func stagedAndWorkingChangesRemainSeparate() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("notes.txt", "one\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "First", body: "")
    try f.write("notes.txt", "two\n")
    let file = try #require(try await f.git.load().files.first)
    try await f.git.stage(file)
    try f.write("notes.txt", "three\n")
    let changed = try #require(try await f.git.load().files.first)
    #expect(changed.isStaged && changed.hasUnstagedChanges)
    #expect(try await f.git.diff(file: changed, staged: true).contains("+two"))
    #expect(try await f.git.diff(file: changed, staged: false).contains("+three"))
    try await f.git.commit(summary: "Second", body: "")
    let snapshot = try await f.git.load()
    #expect(snapshot.commits.map(\.subject) == ["Second", "First"])
    #expect(snapshot.files.first?.isStaged == false)
    #expect(snapshot.files.first?.hasUnstagedChanges == true)
    #expect(try String(contentsOf: f.url.appendingPathComponent("notes.txt"), encoding: .utf8) == "three\n")
}

@Test func branchesAndDetachedHead() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "initial")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try await f.git.createBranch("feature/native-ui")
    #expect(try await f.git.load().branch == "feature/native-ui")
    try await f.git.switchBranch("main")
    let snapshot = try await f.git.load()
    #expect(snapshot.branches.count == 2)
    #expect(snapshot.branches.first { $0.current }?.name == "main")
    _ = try await f.git.run(["switch", "--detach", "HEAD"])
    #expect(try await f.git.load().branch == "Detached HEAD")
    await #expect(throws: (any Error).self) { try await f.git.createBranch("invalid branch") }
    await #expect(throws: (any Error).self) { try await f.git.createBranch("--orphan") }
}

@Test func renameAndBinaryPreview() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("before.txt", "unchanged content")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    _ = try await f.git.run(["mv", "before.txt", "after.txt"])
    let file = try #require(try await f.git.load().files.first)
    #expect(file.originalPath == "before.txt")
    try await f.git.unstage(file)
    #expect(try await f.git.load().files.allSatisfy { !$0.isStaged })
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Rename", body: "")
    let commit = try #require(try await f.git.load().commits.first)
    #expect(try await f.git.files(in: commit).map(\.path) == ["after.txt"])
    try Data([0, 1, 2, 3]).write(to: f.url.appendingPathComponent("image.bin"))
    let binary = try #require(try await f.git.load().files.first)
    #expect(try await f.git.diff(file: binary, staged: false) == "Binary file")
}

@Test func cloneAndRemoteOperations() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "initial")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    let remote = f.url.deletingLastPathComponent().appendingPathComponent("Silver Remote \(UUID().uuidString).git")
    let clone = f.url.deletingLastPathComponent().appendingPathComponent("Silver Clone \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: remote); try? FileManager.default.removeItem(at: clone) }
    _ = try await GitRunner.run(["clone", "--bare", "--", f.url.path, remote.path])
    try await GitRepository.clone(remote: remote.path, to: clone)
    let cloned = GitRepository(url: clone)
    #expect(try await cloned.load().commits.first?.subject == "Initial")
    try await cloned.fetch()
    try await cloned.pull()
    _ = try await f.git.run(["remote", "add", "origin", remote.path])
    _ = try await f.git.run(["push", "-u", "origin", "main"])
    try f.write("file.txt", "updated")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Update", body: "")
    try await f.git.push()
    try await cloned.fetch()
    #expect(try await cloned.load().behind == 1)
    try await cloned.pull()
    #expect(try await cloned.load().commits.first?.subject == "Update")
    await #expect(throws: (any Error).self) { try await GitRepository.clone(remote: "--help", to: clone) }
}

@Test func foldsOnlyUnchangedLines() {
    let context = (1...30).map { " line \($0)" }.joined(separator: "\n")
    let text = "diff --git a/file b/file\n@@ -1,31 +1,31 @@\n\(context)\n-old\n+new\n"
    let document = DiffDocument(text: text)
    let fold = document.blocks.first { $0.isFoldable }
    #expect(fold?.hiddenLineCount == 24)
    #expect(fold?.contextLines == 3)
    #expect(document.blocks.filter { $0.isFoldable }.allSatisfy { $0.lines.allSatisfy { $0.hasPrefix(" ") } })
    #expect(document.blocks.filter { !$0.isFoldable }.flatMap(\.lines).contains("+new"))
    #expect(DiffDocument(text: text, contextLines: 0).blocks.first { $0.isFoldable }?.hiddenLineCount == 30)
    #expect(DiffDocument(text: String(repeating: "+new\n", count: 100)).blocks.allSatisfy { !$0.isFoldable })
    #expect(DiffDocument(text: text, limit: 20).truncated)
}

@Test func discardUnstagedPreservesIndexAndDiscardAllRestoresHead() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("[x] notes.txt", "original\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try f.write("[x] notes.txt", "staged\n")
    try await f.git.stage(try #require(try await f.git.load().files.first))
    try f.write("[x] notes.txt", "unstaged\n")
    var file = try #require(try await f.git.load().files.first)
    try await f.git.discard(file, includingStaged: false)
    #expect(try String(contentsOf: f.url.appendingPathComponent(file.path), encoding: .utf8) == "staged\n")
    file = try #require(try await f.git.load().files.first)
    #expect(file.isStaged && !file.hasUnstagedChanges)
    try await f.git.discard(file, includingStaged: true)
    #expect(try String(contentsOf: f.url.appendingPathComponent(file.path), encoding: .utf8) == "original\n")
    #expect(try await f.git.load().files.isEmpty)
    _ = try await f.git.run(["mv", "[x] notes.txt", "renamed.txt"])
    try await f.git.discard(try #require(try await f.git.load().files.first), includingStaged: true)
    #expect(try await f.git.load().files.isEmpty)
    #expect(FileManager.default.fileExists(atPath: f.url.appendingPathComponent("[x] notes.txt").path))
    #expect(!FileManager.default.fileExists(atPath: f.url.appendingPathComponent("renamed.txt").path))
}

@Test func discardNewFilesMovesTheirContentsToTrash() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("Silver-discard-\(UUID().uuidString).txt", "preserve this")
    let first = try #require(try await f.git.load().files.first)
    let firstTrash = try #require(try await f.git.discard(first, includingStaged: false))
    defer { try? FileManager.default.removeItem(at: firstTrash) }
    #expect(try String(contentsOf: firstTrash, encoding: .utf8) == "preserve this")
    #expect(try await f.git.load().files.isEmpty)
    try f.write("Silver-staged-discard-\(UUID().uuidString).txt", "staged new file")
    try await f.git.stage(try #require(try await f.git.load().files.first))
    let staged = try #require(try await f.git.load().files.first)
    let stagedTrash = try #require(try await f.git.discard(staged, includingStaged: true))
    defer { try? FileManager.default.removeItem(at: stagedTrash) }
    #expect(try String(contentsOf: stagedTrash, encoding: .utf8) == "staged new file")
    #expect(try await f.git.load().files.isEmpty)
}

@Test func mergeCommitDiffUsesFirstParent() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("main.txt", "initial")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try await f.git.createBranch("feature")
    try f.write("feature.txt", "feature")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Feature", body: "")
    try await f.git.switchBranch("main")
    _ = try await f.git.run(["merge", "--no-ff", "feature", "-m", "Merge feature"])
    let commit = try #require(try await f.git.load().commits.first)
    #expect(commit.parents.count == 2)
    #expect(try await f.git.files(in: commit).map(\.path) == ["feature.txt"])
    #expect(try await f.git.diff(commit: commit).contains("+feature"))
}

@Test func diffLineNumbersAndSideBySideAlignment() {
    let patch = "diff --git a/file b/file\n--- a/file\n+++ b/file\n@@ -10,4 +20,5 @@\n same\n-old one\n-old two\n+new one\n+new two\n+new three\n tail\n\\ No newline at end of file\n"
    let inline = DiffLayout(text: patch, sideBySide: false)
    let deleted = inline.rows.compactMap(\.left).filter { $0.kind == .deletion }
    let added = inline.rows.compactMap(\.left).filter { $0.kind == .addition }
    #expect(deleted.map(\.oldNumber) == [11, 12])
    #expect(deleted.allSatisfy { $0.newNumber == nil })
    #expect(added.map(\.newNumber) == [21, 22, 23])
    #expect(added.allSatisfy { $0.oldNumber == nil })
    let split = DiffLayout(text: patch, sideBySide: true)
    let pairs = split.rows.filter { $0.left?.kind == .deletion || $0.right?.kind == .addition }
    #expect(pairs.count == 3)
    #expect(pairs[0].left?.content == "old one")
    #expect(pairs[0].right?.content == "new one")
    #expect(pairs[2].left == nil)
    #expect(pairs[2].right?.newNumber == 23)
    let tail = split.rows.first { $0.left?.content == "tail" }
    #expect(tail?.left?.oldNumber == 13 && tail?.right?.newNumber == 24)
    let twoFiles = DiffLayout(text: patch + "diff --git a/next b/next\n--- /dev/null\n+++ b/next\n@@ -0,0 +1,1 @@\n++++ code\n", sideBySide: false)
    #expect(twoFiles.rows.compactMap(\.left).last { $0.kind == .addition }?.newNumber == 1)
    #expect(twoFiles.rows.compactMap(\.left).last { $0.kind == .addition }?.content == "+++ code")
}

@Test func changeSelectionDefaultsAndRefresh() {
    var selection = ChangeSelection()
    selection.reconcile(paths: ["a", "b"])
    #expect(selection.checked == ["a", "b"])
    selection.set("b", checked: false)
    selection.reconcile(paths: ["a", "b", "c"])
    #expect(selection.checked == ["a", "c"])
    selection.setAll(false)
    selection.reconcile(paths: ["a", "b", "c"])
    #expect(selection.checked.isEmpty)
    selection.setAll(true)
    selection.reconcile(paths: ["b"])
    #expect(selection.checked == ["b"])
}

@Test func selectedCommitPreservesExcludedStagedAndUnstagedWork() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("included.txt", "original")
    try f.write("excluded.txt", "original")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try f.write("included.txt", "selected change")
    try f.write("excluded.txt", "staged excluded")
    let excluded = try #require(try await f.git.load().files.first { $0.path == "excluded.txt" })
    try await f.git.stage(excluded)
    try f.write("excluded.txt", "unstaged excluded")
    try f.write("[new]*.txt", "selected new file\n")
    let snapshot = try await f.git.load()
    let selected = snapshot.files.filter { $0.path != "excluded.txt" }
    let indexBefore = try await f.git.run(["show", ":excluded.txt"])
    try await f.git.commit(files: selected, summary: "Selected files", body: "Only the checked files.")
    let result = try await f.git.load()
    #expect(result.files.map(\.path) == ["excluded.txt"])
    #expect(result.files[0].isStaged && result.files[0].hasUnstagedChanges)
    #expect(try await f.git.run(["show", ":excluded.txt"]) == indexBefore)
    #expect(try await f.git.run(["show", "HEAD:excluded.txt"]) == "original")
    #expect(try String(contentsOf: f.url.appendingPathComponent("excluded.txt"), encoding: .utf8) == "unstaged excluded")
    let commit = try #require(result.commits.first)
    #expect(Set(try await f.git.files(in: commit).map(\.path)) == ["included.txt", "[new]*.txt"])
}

@Test func selectedInitialCommitAndRename() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("first.txt", "first\n")
    try f.write("leave.txt", "leave\n")
    let first = try #require(try await f.git.load().files.first { $0.path == "first.txt" })
    let preview = try await f.git.selectedDiff(files: [first])
    #expect(preview.contains("+first") && !preview.contains("leave.txt"))
    let numbered = DiffLayout(text: preview, sideBySide: false).rows.compactMap(\.left).filter { $0.kind == .addition }
    #expect(numbered.first?.newNumber == 1)
    try await f.git.commit(files: [first], summary: "First file", body: "")
    #expect(try await f.git.load().files.map(\.path) == ["leave.txt"])
    _ = try await f.git.run(["mv", "first.txt", "renamed.txt"])
    let rename = try #require(try await f.git.load().files.first { $0.path == "renamed.txt" })
    try await f.git.commit(files: [rename], summary: "Rename first", body: "")
    #expect(try await f.git.load().files.map(\.path) == ["leave.txt"])
    #expect(try await f.git.run(["ls-tree", "--name-only", "HEAD"]).contains("renamed.txt"))
}

@Test func bringChangesPreservesContentAndExistingStash() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "original\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try await f.git.createBranch("destination")
    try f.write("destination.txt", "destination")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Destination", body: "")
    try await f.git.switchBranch("main")
    try f.write("file.txt", "old stash\n")
    _ = try await f.git.run(["stash", "push", "-m", "Existing stash"])
    let existing = try await f.git.run(["rev-parse", "refs/stash"])
    try f.write("file.txt", "carry this\n")
    try await f.git.stage(try #require(try await f.git.load().files.first))
    try f.write("untracked.txt", "carry new file")
    #expect(try await f.git.bringChanges(to: "destination") == nil)
    let result = try await f.git.load()
    #expect(result.branch == "destination")
    #expect(result.files.first { $0.path == "file.txt" }?.isStaged == true)
    #expect(result.files.first { $0.path == "untracked.txt" }?.isUntracked == true)
    #expect(try String(contentsOf: f.url.appendingPathComponent("file.txt"), encoding: .utf8) == "carry this\n")
    #expect(try await f.git.run(["rev-parse", "refs/stash"]) == existing)
}

@Test func bringConflictingChangesKeepsBackup() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "original\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try await f.git.createBranch("destination")
    try f.write("file.txt", "destination\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Destination", body: "")
    try await f.git.switchBranch("main")
    try f.write("file.txt", "local work\n")
    await #expect(throws: (any Error).self) { try await f.git.switchBranch("destination") }
    let notice = try await f.git.bringChanges(to: "destination")
    #expect(notice?.contains("preserved in stash") == true)
    let snapshot = try await f.git.load()
    #expect(snapshot.branch == "destination")
    #expect(snapshot.files.contains { $0.isConflicted })
    #expect(try await f.git.run(["stash", "show", "-p"]).contains("+local work"))
    let content = try String(contentsOf: f.url.appendingPathComponent("file.txt"), encoding: .utf8)
    #expect(content.contains("local work") && content.contains("destination"))
}

@Test func failedBranchCarryRestoresOriginalWork() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "original\n")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try f.write("file.txt", "keep this\n")
    try await f.git.stage(try #require(try await f.git.load().files.first))
    try f.write("new.txt", "new content")
    await #expect(throws: (any Error).self) { try await f.git.bringChanges(to: "missing-branch") }
    let snapshot = try await f.git.load()
    #expect(snapshot.branch == "main")
    #expect(snapshot.files.first { $0.path == "file.txt" }?.isStaged == true)
    #expect(snapshot.files.first { $0.path == "new.txt" }?.isUntracked == true)
    #expect(try String(contentsOf: f.url.appendingPathComponent("file.txt"), encoding: .utf8) == "keep this\n")
}

@Test func diffPresentationHidesGitHeadersAndSeparatesSections() {
    let patch = "diff --git a/first.swift b/first.swift\nindex abc..def 100644\n--- a/first.swift\n+++ b/first.swift\n@@ -1,2 +1,2 @@\n-old\n+new\n context\n@@ -30,1 +30,1 @@\n-last\n+latest\ndiff --git a/second.txt b/second.txt\nnew file mode 100644\n--- /dev/null\n+++ b/second.txt\n@@ -0,0 +1,1 @@\n+second file\n"
    for split in [false, true] {
        let presentation = DiffLayout(text: patch, sideBySide: split).displayRows
        let text = presentation.flatMap { [$0.left?.text, $0.right?.text].compactMap { $0 } }
        #expect(!text.contains { $0.hasPrefix("diff --git") || $0.hasPrefix("@@") || $0.hasPrefix("index ") || $0.hasPrefix("--- ") || $0.hasPrefix("+++ ") })
        #expect(presentation.compactMap(\.left).filter { $0.kind == .file }.map(\.text) == ["first.swift", "second.txt"])
        #expect(presentation.filter { $0.left?.kind == .hunk }.count == 1)
        #expect(presentation.contains { $0.left?.content == "new" || $0.right?.content == "new" })
    }
}

private func mediaFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

@Test func mediaKindsAndNativeImageDecoding() throws {
    #expect(MediaKind.detect(path: "PHOTO.PNG") == .image)
    #expect(MediaKind.detect(path: "song.mp3") == .audio)
    #expect(MediaKind.detect(path: "song.wav") == .audio)
    #expect(MediaKind.detect(path: "song.m4a") == .audio)
    #expect(MediaKind.detect(path: "code.swift") == nil)
    let before = try MediaImageDecoder.decode(mediaFixture("before.png"))
    let after = try MediaImageDecoder.decode(mediaFixture("after.png"))
    #expect(before.width == 32 && before.height == 24)
    #expect(after.width == 48 && after.height == 24)
    #expect(before.image.width == 32 && after.image.width == 48)
    #expect(throws: (any Error).self) { try MediaImageDecoder.decode(Data("not an image".utf8)) }
}

@Test func mediaPreviewPreservesBinaryDataAndUsesWorkingVersion() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let before = try mediaFixture("before.png")
    let after = try mediaFixture("after.png")
    let path = "picture [1]*.png"
    try before.write(to: f.url.appendingPathComponent(path))
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Add image", body: "")
    try after.write(to: f.url.appendingPathComponent(path))
    let file = try #require(try await f.git.load().files.first)
    let comparison = try #require(await f.git.mediaComparison(file: file))
    #expect(comparison.kind == .image)
    #expect(comparison.before.data == before)
    #expect(comparison.after.data == after)
    #expect(try await GitRunner.runData(["show", "HEAD:" + path], at: f.url) == before)
    await #expect(throws: (any Error).self) { try await GitRunner.runData(["show", "HEAD:" + path], at: f.url, maximumBytes: 10) }
    try await f.git.stage(file)
    try before.write(to: f.url.appendingPathComponent(path))
    let changed = try #require(try await f.git.load().files.first)
    let working = try #require(await f.git.mediaComparison(file: changed))
    #expect(working.after.data == before)
    #expect(try await GitRunner.runData(["show", ":" + path], at: f.url) == after)
}

@Test func mediaPreviewHandlesAdditionsDeletionsAndRootCommits() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let data = try mediaFixture("before.png")
    let url = f.url.appendingPathComponent("new.png")
    try data.write(to: url)
    let new = try #require(try await f.git.load().files.first)
    let untracked = try #require(await f.git.mediaComparison(file: new))
    if case .absent = untracked.before {} else { Issue.record("New files have no old version") }
    #expect(untracked.after.data == data)
    try await f.git.commit(files: [new], summary: "Add image", body: "")
    let initial = try #require(try await f.git.load().commits.first)
    let added = try #require(try await f.git.files(in: initial).first)
    let root = try #require(await f.git.mediaComparison(commit: initial, file: added))
    if case .absent = root.before {} else { Issue.record("Root commits have no old version") }
    #expect(root.after.data == data)
    try FileManager.default.removeItem(at: url)
    let removed = try #require(try await f.git.load().files.first)
    let deleted = try #require(await f.git.mediaComparison(file: removed))
    #expect(deleted.before.data == data)
    if case .absent = deleted.after {} else { Issue.record("Deleted files have no working version") }
    try await f.git.commit(files: [removed], summary: "Remove image", body: "")
    let deletion = try #require(try await f.git.load().commits.first)
    let deletedFile = try #require(try await f.git.files(in: deletion).first)
    let history = try #require(await f.git.mediaComparison(commit: deletion, file: deletedFile))
    #expect(history.before.data == data)
    if case .absent = history.after {} else { Issue.record("Deletion commits have no new version") }
}

@Test func renamedMediaUsesOriginalPathInWorkingTreeAndHistory() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let data = try mediaFixture("before.wav")
    try data.write(to: f.url.appendingPathComponent("old sound.wav"))
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Add sound", body: "")
    _ = try await f.git.run(["mv", "old sound.wav", "new sound.wav"])
    let file = try #require(try await f.git.load().files.first)
    let working = try #require(await f.git.mediaComparison(file: file))
    #expect(working.kind == .audio)
    #expect(working.before.data == data && working.after.data == data)
    try await f.git.commit(files: [file], summary: "Rename sound", body: "")
    let commit = try #require(try await f.git.load().commits.first)
    let renamed = try #require(try await f.git.files(in: commit).first)
    #expect(renamed.originalPath == "old sound.wav")
    let history = try #require(await f.git.mediaComparison(commit: commit, file: renamed))
    #expect(history.before.data == data && history.after.data == data)
}

@Test func mediaPreviewAvoidsSymlinksAndOversizedFiles() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let source = try #require(Bundle.module.url(forResource: "before.png", withExtension: nil, subdirectory: "Fixtures"))
    try FileManager.default.createSymbolicLink(at: f.url.appendingPathComponent("link.png"), withDestinationURL: source)
    let link = try #require(try await f.git.load().files.first)
    let linked = try #require(await f.git.mediaComparison(file: link))
    if case .unavailable = linked.after {} else { Issue.record("Media previews must not follow symbolic links") }
    let large = f.url.appendingPathComponent("large.wav")
    FileManager.default.createFile(atPath: large.path, contents: nil)
    let handle = try FileHandle(forWritingTo: large)
    try handle.truncate(atOffset: UInt64(GitRepository.mediaPreviewLimit + 1))
    try handle.close()
    let file = try #require(try await f.git.load().files.first { $0.path == "large.wav" })
    let comparison = try #require(await f.git.mediaComparison(file: file))
    if case .unavailable(let message) = comparison.after { #expect(message.contains("128 MB")) }
    else { Issue.record("Oversized files should not be loaded into memory") }
}

@Test func fullScreenHeaderInsetsDoNotApplyWindowedOffset() {
    #expect(WindowHeaderInsets(fullScreen: false, measuredTitlebar: 52).contentOverlap == 52)
    #expect(WindowHeaderInsets(fullScreen: false, measuredTitlebar: 52).sidebarTop == 52)
    #expect(WindowHeaderInsets(fullScreen: true, measuredTitlebar: 52).contentOverlap == 0)
    #expect(WindowHeaderInsets(fullScreen: true, measuredTitlebar: 52).sidebarTop == 0)
    #expect(WindowHeaderInsets(fullScreen: false, measuredTitlebar: -10).contentOverlap == 0)
    #expect(WindowHeaderInsets(fullScreen: false, measuredTitlebar: .nan).contentOverlap == 0)
}

@Test func commitPromptSummarisesEveryFileAndSharesTheBudget() {
    let big = (1...2_000).map { "+let value\($0) = \($0)" }.joined(separator: "\n")
    let diff = """
    diff --git a/Sources/Login.swift b/Sources/Login.swift
    new file mode 100644
    --- /dev/null
    +++ b/Sources/Login.swift
    @@ -0,0 +1,2000 @@
    \(big)
    diff --git a/Sources/Session.swift b/Sources/Session.swift
    --- a/Sources/Session.swift
    +++ b/Sources/Session.swift
    @@ -1,2 +1,2 @@
    -var token = ""
    +var token: String?
    diff --git a/Old.swift b/Old.swift
    deleted file mode 100644
    --- a/Old.swift
    +++ /dev/null
    @@ -1 +0,0 @@
    -struct Old {}
    """
    let files = CommitPrompt.files(in: diff)
    #expect(files.map(\.path) == ["Sources/Login.swift", "Sources/Session.swift", "Old.swift"])
    #expect(files[0].isNew && files[0].additions == 2_000)
    #expect(files[1].additions == 1 && files[1].deletions == 1)
    #expect(files[2].isDeleted && files[2].deletions == 1)
    let prompt = CommitPrompt.user(diff: diff, limit: 2_000)
    // The small files survive intact even though the first file alone exceeds the budget.
    #expect(prompt.contains("+ var token: String?"))
    #expect(prompt.contains("- struct Old {}"))
    #expect(prompt.contains("more lines in this file not shown"))
    #expect(prompt.contains("Sources/Login.swift (new +2000)"))
    #expect(prompt.count < 3_000)
}

@Test func commitSummaryCleanupRemovesModelFormatting() {
    #expect(CommitPrompt.clean(summary: "Summary: Add login flow") == "Add login flow")
    #expect(CommitPrompt.clean(summary: "## **Add login flow**") == "Add login flow")
    #expect(CommitPrompt.clean(summary: "`Fix crash`") == "Fix crash")
}

@Test func commitPromptListsDeclarationsAndRejectsUngroundedSummaries() {
    let diff = """
    diff --git a/Scene/HotelViewport.swift b/Scene/HotelViewport.swift
    --- a/Scene/HotelViewport.swift
    +++ b/Scene/HotelViewport.swift
    @@ -1,4 +1,6 @@
    -    func zoom(to room: Room) {
    +    func zoom(to room: Room, animated: Bool) {
    +    struct ViewportCamera {
    +    // the class of problems this fixes
    -    func legacyPan() {}
    """
    let file = CommitPrompt.files(in: diff)[0]
    #expect(file.added == ["struct ViewportCamera"])
    #expect(file.changed == ["func zoom"])
    #expect(file.removed == ["func legacyPan"])
    #expect(CommitPrompt.user(diff: diff, limit: 6_000).contains("adds struct ViewportCamera; changes func zoom; removes func legacyPan"))
    #expect(!CommitPrompt.isGrounded(summary: "Add login controller and session handling", in: diff))
    #expect(!CommitPrompt.isGrounded(summary: "Update files", in: diff))
    #expect(CommitPrompt.isGrounded(summary: "Animate viewport zoom between rooms", in: diff))
}

@Test func stagingAnAlreadyStagedDeletionCommitsIt() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try FileManager.default.createDirectory(at: f.url.appendingPathComponent("html5/assets"), withIntermediateDirectories: true)
    try f.write("html5/assets/signature.svg", "<svg/>")
    try f.write("keep.txt", "keep")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    _ = try await f.git.run(["rm", "--quiet", "--", "html5/assets/signature.svg"])
    let deleted = try #require(try await f.git.load().files.first { $0.path == "html5/assets/signature.svg" })
    #expect(deleted.indexStatus == "D")
    #expect(try await f.git.vanishedFiles([deleted]).isEmpty)
    try await f.git.commit(files: [deleted], summary: "Remove signature", body: "")
    #expect(try await f.git.load().files.isEmpty)
    #expect(try await f.git.load().commits.first?.subject == "Remove signature")
}

@Test func filesThatVanishAfterLoadingAreReported() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("tracked.txt", "one")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    try f.write("tracked.txt", "two")
    try f.write("new.txt", "new")
    try f.write("kept.txt", "kept")
    let files = try await f.git.load().files
    try FileManager.default.removeItem(at: f.url.appendingPathComponent("tracked.txt"))
    try FileManager.default.removeItem(at: f.url.appendingPathComponent("new.txt"))
    let vanished = try await f.git.vanishedFiles(files)
    #expect(Set(vanished) == [VanishedFile(path: "tracked.txt", trackedInHead: true), VanishedFile(path: "new.txt", trackedInHead: false)])
    let stale = try #require(files.first { $0.path == "new.txt" })
    await #expect(throws: (any Error).self) { try await f.git.commit(files: [stale], summary: "Add new", body: "") }
    do { try await f.git.commit(files: [stale], summary: "Add new", body: "") }
    catch { #expect(await f.git.vanishedFile(from: error) == VanishedFile(path: "new.txt", trackedInHead: false)) }
    try await f.git.restoreFromHead(["tracked.txt"])
    #expect(try String(contentsOf: f.url.appendingPathComponent("tracked.txt"), encoding: .utf8) == "one")
    let kept = try #require(files.first { $0.path == "kept.txt" })
    try await f.git.commit(files: [kept], summary: "Add kept", body: "")
    #expect(try await f.git.load().commits.first?.subject == "Add kept")
}

@Test func unmatchedPathspecParsing() {
    #expect(GitParser.unmatchedPathspec("fatal: pathspec 'html5/assets/peter day.svg' did not match any files") == "html5/assets/peter day.svg")
    #expect(GitParser.unmatchedPathspec("error: pathspec 'a.txt' did not match any file(s) known to git") == "a.txt")
    #expect(GitParser.unmatchedPathspec("fatal: not a git repository") == nil)
}

@Test func publishSetsUpstreamForNewBranches() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    try f.write("file.txt", "initial")
    _ = try await f.git.run(["add", "--all"])
    try await f.git.commit(summary: "Initial", body: "")
    #expect(await f.git.upstream() == nil)
    await #expect(throws: (any Error).self) { try await f.git.publish() }
    let remote = f.url.deletingLastPathComponent().appendingPathComponent("Silver Publish \(UUID().uuidString).git")
    defer { try? FileManager.default.removeItem(at: remote) }
    _ = try await GitRunner.run(["init", "--bare", "--quiet", "--", remote.path])
    _ = try await f.git.run(["remote", "add", "backup", remote.path])
    #expect(try await f.git.publishRemote() == "backup")
    try await f.git.createBranch("feature/new")
    try await f.git.publish()
    #expect(await f.git.upstream() == "backup/feature/new")
}

private struct SyncFixture {
    let local: Fixture
    let peer: Fixture
    let remote: URL

    static func make() async throws -> SyncFixture {
        let local = try await Fixture.make()
        let remote = local.url.deletingLastPathComponent().appendingPathComponent("Silver Sync \(UUID().uuidString).git")
        let peer = try await Fixture.make()
        do {
            try local.write("file.txt", "initial\n")
            try local.write("draft.txt", "original\n")
            _ = try await local.git.run(["add", "--all"])
            try await local.git.commit(summary: "Initial", body: "")
            _ = try await GitRunner.run(["clone", "--bare", "--", local.url.path, remote.path])
            for fixture in [local, peer] {
                _ = try await fixture.git.run(["remote", "add", "origin", remote.path])
                _ = try await fixture.git.run(["fetch", "origin"])
                _ = try await fixture.git.run(["reset", "--hard", "origin/main"])
                _ = try await fixture.git.run(["branch", "--set-upstream-to=origin/main"])
            }
            return SyncFixture(local: local, peer: peer, remote: remote)
        } catch {
            local.clean(); peer.clean()
            try? FileManager.default.removeItem(at: remote)
            throw error
        }
    }

    func commit(_ fixture: Fixture, path: String, text: String, summary: String) async throws {
        try fixture.write(path, text)
        _ = try await fixture.git.run(["add", "--", path])
        try await fixture.git.commit(summary: summary, body: "")
    }

    func remoteHead() async throws -> String {
        try await GitRunner.run(["rev-parse", "refs/heads/main"], at: remote)
    }

    func clean() {
        local.clean(); peer.clean()
        try? FileManager.default.removeItem(at: remote)
    }
}

@Test func pullMergesDivergedBranchesRegardlessOfPullConfiguration() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    let localHead = try await f.local.git.run(["rev-parse", "HEAD"])
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    let remoteHead = try await f.remoteHead()
    _ = try await f.local.git.run(["config", "pull.ff", "only"])
    _ = try await f.local.git.run(["config", "pull.rebase", "true"])
    try await f.local.git.pull()
    let snapshot = try await f.local.git.load()
    #expect(snapshot.ahead == 2 && snapshot.behind == 0)
    #expect(snapshot.commits.first?.parents == [localHead, remoteHead].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    #expect(snapshot.files.isEmpty)
    #expect(try await f.remoteHead() == remoteHead) // Pull never pushes.
}

@Test(arguments: [false, true]) func pushRecoversFromStaleRemote(fetched: Bool) async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    let localHead = try await f.local.git.run(["rev-parse", "HEAD"])
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    let remoteHead = try await f.remoteHead()
    if fetched { try await f.local.git.fetch() }
    // Excluded changes and their index state must survive Commit & Push recovery.
    try f.local.write("draft.txt", "existing stash\n")
    _ = try await f.local.git.run(["stash", "push", "-m", "Existing stash"])
    let existingStash = try await f.local.git.run(["rev-parse", "refs/stash"])
    try f.local.write("draft.txt", "staged draft\n")
    _ = try await f.local.git.run(["add", "draft.txt"])
    try f.local.write("draft.txt", "unstaged draft\n")
    try f.local.write("new [1].txt", "untracked work")
    let before = try await f.local.git.run(["status", "--porcelain=v1", "-z"])
    let staged = try await f.local.git.run(["diff", "--cached"])
    let unstaged = try await f.local.git.run(["diff"])
    try await f.local.git.push()
    let snapshot = try await f.local.git.load()
    #expect(snapshot.ahead == 0 && snapshot.behind == 0)
    #expect(snapshot.commits.first?.parents == [localHead, remoteHead].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    #expect(try await f.remoteHead() == f.local.git.run(["rev-parse", "HEAD"]))
    #expect(try await f.local.git.run(["status", "--porcelain=v1", "-z"]) == before)
    #expect(try await f.local.git.run(["diff", "--cached"]) == staged)
    #expect(try await f.local.git.run(["diff"]) == unstaged)
    #expect(try await f.local.git.run(["rev-parse", "refs/stash"]) == existingStash)
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("new [1].txt"), encoding: .utf8) == "untracked work")
}

@Test(arguments: [false, true]) func syncConflictsRestoreOriginalWork(pushing: Bool) async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "file.txt", text: "local version\n", summary: "Local change")
    let localHead = try await f.local.git.run(["rev-parse", "HEAD"])
    try await f.commit(f.peer, path: "file.txt", text: "remote version\n", summary: "Remote change")
    try await f.peer.git.push()
    let remoteHead = try await f.remoteHead()
    try f.local.write("draft.txt", "staged work\n")
    _ = try await f.local.git.run(["add", "draft.txt"])
    try f.local.write("draft.txt", "working draft\n")
    try f.local.write("new.txt", "new work")
    let before = try await f.local.git.run(["status", "--porcelain=v1", "-z"])
    let staged = try await f.local.git.run(["diff", "--cached"])
    do {
        if pushing { try await f.local.git.push() } else { try await f.local.git.pull() }
        Issue.record("Conflicting edits must stop the sync")
    } catch {
        #expect(error.localizedDescription.contains("file.txt"))
        #expect(error.localizedDescription.contains("update was cancelled"))
    }
    #expect(try await f.local.git.run(["rev-parse", "HEAD"]) == localHead)
    #expect(try await f.remoteHead() == remoteHead)
    #expect(try await f.local.git.run(["status", "--porcelain=v1", "-z"]) == before)
    #expect(try await f.local.git.run(["diff", "--cached"]) == staged)
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("draft.txt"), encoding: .utf8) == "working draft\n")
    #expect(try await f.local.git.run(["stash", "list"]).isEmpty)
    await #expect(throws: (any Error).self) { try await f.local.git.run(["rev-parse", "--verify", "MERGE_HEAD"]) }
}

@Test func syncKeepsStashWhenUncommittedWorkCannotBeRestored() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    try await f.commit(f.peer, path: "draft.txt", text: "remote draft\n", summary: "Remote change")
    try await f.peer.git.push()
    let remoteHead = try await f.remoteHead()
    try f.local.write("draft.txt", "unsaved draft\n")
    do {
        try await f.local.git.push()
        Issue.record("Failed restoration must stop the push")
    } catch { #expect(error.localizedDescription.contains("preserved in stash")) }
    #expect(try await f.remoteHead() == remoteHead)
    #expect(try await f.local.git.run(["stash", "show", "-p"]).contains("+unsaved draft"))
}

@Test func publishingAnExistingRemoteBranchAlsoRecovers() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    _ = try await f.local.git.run(["branch", "--unset-upstream"])
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    try await f.local.git.publish()
    #expect(await f.local.git.upstream() == "origin/main")
    #expect(try await f.local.git.load().ahead == 0)
    #expect(try await f.local.git.load().behind == 0)
}

@Test func hookRejectionsDoNotTriggerAutomaticIntegration() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    try await f.local.git.pull()
    let localHead = try await f.local.git.run(["rev-parse", "HEAD"])
    let hook = f.remote.appendingPathComponent("hooks/pre-receive")
    try "#!/bin/sh\necho 'Push denied by hook' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    _ = try await GitRunner.run(["config", "core.hooksPath", f.remote.appendingPathComponent("hooks").path], at: f.remote)
    do {
        try await f.local.git.push()
        Issue.record("Hook rejection must be reported")
    } catch { #expect(error.localizedDescription.contains("Push denied by hook")) }
    #expect(try await f.local.git.run(["rev-parse", "HEAD"]) == localHead)
    #expect(try await f.local.git.run(["stash", "list"]).isEmpty)
}

@Test func pullDoesNotAbortAnExistingMerge() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await f.commit(f.local, path: "file.txt", text: "local\n", summary: "Local change")
    try await f.commit(f.peer, path: "file.txt", text: "remote\n", summary: "Remote change")
    try await f.peer.git.push()
    try await f.local.git.fetch()
    await #expect(throws: (any Error).self) { try await f.local.git.run(["merge", "origin/main"]) }
    let mergeHead = try await f.local.git.run(["rev-parse", "MERGE_HEAD"])
    let status = try await f.local.git.run(["status", "--porcelain=v1", "-z"])
    do {
        try await f.local.git.pull()
        Issue.record("An existing merge must be left alone")
    } catch { #expect(error.localizedDescription.contains("current Git operation")) }
    #expect(try await f.local.git.run(["rev-parse", "MERGE_HEAD"]) == mergeHead)
    #expect(try await f.local.git.run(["status", "--porcelain=v1", "-z"]) == status)
}

@Test func pushRecoveryUsesTheConfiguredPushDestination() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    let backup = f.remote.deletingLastPathComponent().appendingPathComponent("Silver Backup \(UUID().uuidString).git")
    defer { try? FileManager.default.removeItem(at: backup) }
    _ = try await GitRunner.run(["clone", "--bare", "--", f.remote.path, backup.path])
    let originalHead = try await f.remoteHead()
    for fixture in [f.local, f.peer] {
        _ = try await fixture.git.run(["remote", "add", "backup", backup.path])
        _ = try await fixture.git.run(["config", "branch.main.pushRemote", "backup"])
    }
    try await f.commit(f.local, path: "local.txt", text: "local", summary: "Local change")
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    try await f.local.git.push()
    #expect(try await f.remoteHead() == originalHead)
    #expect(try await GitRunner.run(["rev-parse", "refs/heads/main"], at: backup) == f.local.git.run(["rev-parse", "HEAD"]))
    #expect(try await f.local.git.load().commits.contains { $0.subject == "Remote change" })
}

@Test func dirtySubmoduleDoesNotRestoreOrDropAnExistingStash() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    _ = try await f.local.git.run(["-c", "protocol.file.allow=always", "submodule", "add", f.remote.path, "module"])
    try await f.local.git.commit(summary: "Add module", body: "")
    try await f.local.git.push()
    try await f.peer.git.pull()
    try f.local.write("draft.txt", "old stashed work\n")
    _ = try await f.local.git.run(["stash", "push", "-m", "Existing stash"])
    let existingStash = try await f.local.git.run(["stash", "list", "--format=%H"])
    try f.local.write("module/draft.txt", "module work\n")
    try await f.commit(f.peer, path: "remote.txt", text: "remote", summary: "Remote change")
    try await f.peer.git.push()
    try await f.local.git.pull()
    #expect(try await f.local.git.run(["stash", "list", "--format=%H"]) == existingStash)
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("draft.txt"), encoding: .utf8) == "original\n")
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("module/draft.txt"), encoding: .utf8) == "module work\n")
    #expect(try await f.local.git.load().commits.first?.subject == "Remote change")
}

private func rejectLargeFiles(at remote: URL) async throws {
    let hooks = remote.appendingPathComponent("hooks")
    let hook = hooks.appendingPathComponent("pre-receive")
    // Emulate GitHub's actual blob-size check over every incoming commit, not just HEAD.
    try """
    #!/bin/sh
    while read old new ref; do
      case "$old" in 000*) range="$new" ;; *) range="$old..$new" ;; esac
      if git rev-list --objects --no-object-names "$range" | git cat-file --batch-check | awk '$2 == "blob" && $3 > 104857600 { large=1 } END { exit !large }'; then
        echo "error: File output/reel/vacation-reel.mp4 exceeds GitHub's file size limit of 100.00 MB" >&2
        echo "error: GH001: Large files detected. You may want to try Git Large File Storage" >&2
        exit 1
      fi
    done
    """.write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    _ = try await GitRunner.run(["config", "core.hooksPath", hooks.path], at: remote)
}

private func writeLargeFile(_ fixture: Fixture, path: String) throws {
    let url = fixture.url.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let file = try FileHandle(forWritingTo: url)
    try file.truncate(atOffset: 101 * 1_024 * 1_024)
    try file.close()
}

@Test(arguments: [false, true]) func largeFilePushConvertsOnlyUnpublishedCommits(publish: Bool) async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await rejectLargeFiles(at: f.remote)
    let published = try await f.remoteHead()
    let path = "output/reel/vacation [1], final.mp4"
    try writeLargeFile(f.local, path: path)
    let content = try await f.local.git.run(["hash-object", "--no-filters", "--", path])
    _ = try await f.local.git.run(["add", "--all"])
    try await f.local.git.commit(summary: "Add vacation reel", body: "Keep the full video.")
    let original = try await f.local.git.run(["rev-parse", "HEAD"])
    _ = try await f.local.git.run(["branch", "untouched"])
    _ = try await f.local.git.run(["tag", "unpublished-tag"])
    let hook = f.local.url.appendingPathComponent(".git/hooks/pre-push")
    let hookScript = "#!/bin/sh\nexit 0\n"
    if publish {
        try hookScript.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        _ = try await f.local.git.run(["config", "core.hooksPath", hook.deletingLastPathComponent().path])
    }
    if publish { _ = try await f.local.git.run(["branch", "--unset-upstream"]) }
    try f.local.write("draft.txt", "existing stash\n")
    _ = try await f.local.git.run(["stash", "push", "-m", "Existing stash"])
    let stash = try await f.local.git.run(["stash", "list", "--format=%H"])
    try f.local.write("draft.txt", "staged draft\n")
    _ = try await f.local.git.run(["add", "draft.txt"])
    try f.local.write("draft.txt", "working draft\n")
    try f.local.write("untracked.txt", "leave this alone")
    let status = try await f.local.git.run(["status", "--porcelain=v1", "-z"])
    let staged = try await f.local.git.run(["diff", "--cached"])
    let progress = ProgressRecords()
    if publish { try await f.local.git.publish(progress: { await progress.record($0) }) }
    else { try await f.local.git.push(progress: { await progress.record($0) }) }
    #expect(await progress.samples.contains { $0.phase == "Uploading large files" && $0.fraction == 1 })
    let pointer = try await f.local.git.run(["show", "HEAD:" + path])
    #expect(pointer.hasPrefix("version https://git-lfs.github.com/spec/v1\n"))
    #expect(pointer.contains("size 105906176"))
    let oid = try #require(pointer.split(separator: "\n").first { $0.hasPrefix("oid sha256:") }).dropFirst(11)
    let object = f.remote.appendingPathComponent("lfs/objects/\(oid.prefix(2))/\(oid.dropFirst(2).prefix(2))/\(oid)")
    #expect(FileManager.default.fileExists(atPath: object.path)) // Bytes uploaded, not just a pointer.
    #expect(try await f.local.git.run(["hash-object", "--no-filters", "--", path]) == content)
    #expect(try await f.local.git.run(["rev-parse", "HEAD^"]) == published)
    #expect(try await f.remoteHead() == f.local.git.run(["rev-parse", "HEAD"]))
    #expect(await f.local.git.upstream() == "origin/main")
    #expect(try await f.local.git.run(["rev-parse", "untouched"]) == original)
    #expect(try await f.local.git.run(["rev-parse", "unpublished-tag"]) == original)
    #expect(try await f.local.git.run(["for-each-ref", "--format=%(objectname)", "refs/silver/backups/lfs"]) == original)
    #expect(try await f.local.git.run(["for-each-ref", "refs/silver/lfs-remote"]).isEmpty)
    #expect(try await f.local.git.run(["status", "--porcelain=v1", "-z"]) == status)
    #expect(try await f.local.git.run(["diff", "--cached"]) == staged)
    #expect(try await f.local.git.run(["stash", "list", "--format=%H"]) == stash)
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("draft.txt"), encoding: .utf8) == "working draft\n")
    #expect(try await f.local.git.load().commits.first?.subject == "Add vacation reel")
    #expect(try await f.local.git.load().commits.first?.body == "Keep the full video.")
    if publish { #expect(try String(contentsOf: hook, encoding: .utf8) == hookScript) }
    // Future uploads must also work when hooks are disabled, as in this fixture.
    try await f.commit(f.local, path: path, text: "new video bytes", summary: "Replace reel")
    try await f.local.git.push()
    #expect(try await f.remoteHead() == f.local.git.run(["rev-parse", "HEAD"]))
}

@Test func largeFileRecoveryHandlesOlderDeletedFilesAndDivergence() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await rejectLargeFiles(at: f.remote)
    try writeLargeFile(f.local, path: "old.mp4")
    _ = try await f.local.git.run(["add", "old.mp4"])
    try await f.local.git.commit(summary: "Add old video", body: "")
    _ = try await f.local.git.run(["rm", "old.mp4"])
    try await f.local.git.commit(summary: "Remove old video", body: "")
    try await f.commit(f.peer, path: "remote.txt", text: "incoming", summary: "Remote change")
    try await f.peer.git.push()
    let remoteHead = try await f.remoteHead()
    try await f.local.git.push()
    #expect(try await f.remoteHead() == f.local.git.run(["rev-parse", "HEAD"]))
    _ = try await f.local.git.run(["merge-base", "--is-ancestor", remoteHead.trimmingCharacters(in: .whitespacesAndNewlines), "HEAD"])
    let subjects = try await f.local.git.load().commits.map(\.subject)
    #expect(subjects.contains("Add old video") && subjects.contains("Remove old video") && subjects.contains("Remote change"))
    #expect(!FileManager.default.fileExists(atPath: f.local.url.appendingPathComponent("old.mp4").path))
    #expect(try await f.local.git.run(["show", "HEAD~2:old.mp4"]).hasPrefix("version https://git-lfs.github.com/spec/v1"))
}

@Test func largeFileRecoveryLeavesPublishedHistoryOnOtherRemotesAlone() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await rejectLargeFiles(at: f.remote)
    try writeLargeFile(f.local, path: "published.mp4")
    _ = try await f.local.git.run(["add", "published.mp4"])
    try await f.local.git.commit(summary: "Already published elsewhere", body: "")
    let original = try await f.local.git.run(["rev-parse", "HEAD"])
    let other = f.remote.deletingLastPathComponent().appendingPathComponent("Silver Published \(UUID().uuidString).git")
    defer { try? FileManager.default.removeItem(at: other) }
    _ = try await GitRunner.run(["clone", "--bare", "--", f.local.url.path, other.path])
    _ = try await f.local.git.run(["remote", "add", "other", other.path])
    do {
        try await f.local.git.push()
        Issue.record("Already published commits must not be rewritten automatically")
    } catch { #expect(error.localizedDescription.contains("unpublished commits")) }
    #expect(try await f.local.git.run(["rev-parse", "HEAD"]) == original)
    #expect(try await GitRunner.run(["rev-parse", "refs/heads/main"], at: other) == original)
    #expect(try await f.local.git.run(["for-each-ref", "refs/silver/lfs-remote"]).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: f.local.url.appendingPathComponent(".gitattributes").path))
}

@Test func largeFileRejectionDetectionDoesNotTreatOtherHooksAsFileLimits() {
    #expect(GitLargeFileRecovery.isRejection("remote: error: File video.mp4 exceeds GitHub's file size limit of 100.00 MB\nremote: error: GH001: Large files detected."))
    #expect(!GitLargeFileRecovery.isRejection("remote: pre-receive hook declined"))
    #expect(!GitLargeFileRecovery.isRejection("remote: Git LFS storage quota exceeded"))
    #expect(!GitLargeFileRecovery.isRejection("remote: error: GH001: Large files detected."))
}

@Test func largeFileRecoveryPublishesAnInitialCommit() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let remote = f.url.deletingLastPathComponent().appendingPathComponent("Silver Initial LFS \(UUID().uuidString).git")
    defer { try? FileManager.default.removeItem(at: remote) }
    _ = try await GitRunner.run(["init", "--bare", "--quiet", "--", remote.path])
    try await rejectLargeFiles(at: remote)
    _ = try await f.git.run(["remote", "add", "origin", remote.path])
    try writeLargeFile(f, path: "first.mp4")
    _ = try await f.git.run(["add", "first.mp4"])
    try await f.git.commit(summary: "Initial video", body: "")
    try await f.git.publish()
    #expect(await f.git.upstream() == "origin/main")
    #expect(try await f.git.run(["show", "HEAD:first.mp4"]).hasPrefix("version https://git-lfs.github.com/spec/v1"))
    #expect(try await GitRunner.run(["rev-parse", "refs/heads/main"], at: remote) == f.git.run(["rev-parse", "HEAD"]))
    #expect(try await f.git.load().files.isEmpty)
}

@Test func failedLargeFileMigrationLeavesOriginalWorkAndHistoryIntact() async throws {
    let f = try await SyncFixture.make()
    defer { f.clean() }
    try await rejectLargeFiles(at: f.remote)
    try f.local.write("attributes.txt", "*.txt text\n")
    try FileManager.default.createSymbolicLink(atPath: f.local.url.appendingPathComponent(".gitattributes").path, withDestinationPath: "attributes.txt")
    try writeLargeFile(f.local, path: "video.mp4")
    _ = try await f.local.git.run(["add", "--all"])
    try await f.local.git.commit(summary: "Add video and attributes", body: "")
    let head = try await f.local.git.run(["rev-parse", "HEAD"])
    let remoteHead = try await f.remoteHead()
    try f.local.write("draft.txt", "staged\n")
    _ = try await f.local.git.run(["add", "draft.txt"])
    try f.local.write("draft.txt", "unstaged\n")
    let status = try await f.local.git.run(["status", "--porcelain=v1", "-z"])
    let staged = try await f.local.git.run(["diff", "--cached"])
    await #expect(throws: (any Error).self) { try await f.local.git.push() }
    #expect(try await f.local.git.run(["rev-parse", "HEAD"]) == head)
    #expect(try await f.remoteHead() == remoteHead)
    #expect(try await f.local.git.run(["status", "--porcelain=v1", "-z"]) == status)
    #expect(try await f.local.git.run(["diff", "--cached"]) == staged)
    #expect(try String(contentsOf: f.local.url.appendingPathComponent("draft.txt"), encoding: .utf8) == "unstaged\n")
    #expect(try await f.local.git.run(["for-each-ref", "refs/silver/lfs-remote"]).isEmpty)
}

@Test func parsesPushTransferPhasesAndSpeed() {
    let writing = GitTransferProgress.parse("Writing objects:  42% (21/50), 12.30 MiB | 4.10 MiB/s")
    #expect(writing?.phase == "Uploading")
    #expect(writing?.fraction == 0.42)
    #expect(writing?.transferred == "12.30 MiB")
    #expect(writing?.speed == "4.10 MiB/s")
    let lfs = GitTransferProgress.parse("Uploading LFS objects: 100% (2/2), 210 MB | 35 MB/s, done.")
    #expect(lfs?.phase == "Uploading large files")
    #expect(lfs?.fraction == 1)
    #expect(lfs?.speed == "35 MB/s")
    #expect(GitTransferProgress.parse("Compressing objects:  25% (1/4)")?.fraction == 0.25)
    #expect(GitTransferProgress.parse("Counting objects: 100% (4/4), done.")?.speed == nil)
    #expect(GitTransferProgress.parse("Enumerating objects: 4, done.")?.fraction == nil)
    #expect(GitTransferProgress.parse("remote: Writing objects: 50% (1/2)") == nil)
    #expect(GitTransferProgress.parse("Writing objects: 150% (3/2)") == nil)
    #expect(GitTransferProgress.parse("fatal: unable to connect") == nil)
}

private actor ProgressRecords {
    var lines: [(String, Date)] = []
    var samples: [GitTransferProgress] = []
    func record(_ line: String) { lines.append((line, Date())) }
    func record(_ sample: GitTransferProgress) { samples.append(sample) }
}

@Test func streamsCarriageReturnsAndPartialUTF8BeforeCommandExits() async throws {
    let records = ProgressRecords()
    let script = "!printf 'first\\r'; printf '\\303' >&2; sleep 0.2; printf '\\251\\r' >&2; sleep 1; printf 'last'"
    let output = try await GitRunner.run(["-c", "alias.silver-progress=" + script, "silver-progress"], progress: { line in
        await records.record(line)
    })
    let finished = Date()
    let lines = await records.lines
    #expect(output == "first\rlast")
    #expect(lines.map(\.0).contains("é"))
    #expect(lines.map(\.0).contains("last"))
    let first = try #require(lines.first { $0.0 == "first" })
    #expect(finished.timeIntervalSince(first.1) > 0.5)
}

@Test func streamedGitFailurePreservesDiagnosticAndPorcelainOutput() async throws {
    let records = ProgressRecords()
    do {
        _ = try await GitRunner.run(["-c", "alias.silver-failure=!printf 'porcelain'; printf 'rejected\\r' >&2; exit 1", "silver-failure"], progress: { line in
            await records.record(line)
        })
        Issue.record("Expected the command to fail")
    } catch let failure as GitFailure {
        #expect(failure.standardOutput == "porcelain")
        #expect(failure.message == "rejected")
    }
    #expect(await records.lines.map(\.0).contains("rejected"))
}

@Test func publishAndPushReportProgressToLocalRemote() async throws {
    let f = try await Fixture.make()
    defer { f.clean() }
    let remote = f.url.appendingPathComponent("remote.git")
    _ = try await GitRunner.run(["init", "--bare", remote.path])
    _ = try await f.git.run(["remote", "add", "origin", remote.path])
    try f.write("file.txt", "initial\n")
    _ = try await f.git.run(["add", "file.txt"])
    try await f.git.commit(summary: "Initial", body: "")
    let publishing = ProgressRecords()
    try await f.git.publish(progress: { await publishing.record($0) })
    #expect(try await f.git.load().branches.first(where: \.current)?.upstream == "origin/main")
    #expect(await publishing.samples.contains { $0.phase == "Uploading" && $0.fraction == 1 })
    try f.write("file.txt", "updated\n")
    _ = try await f.git.run(["add", "file.txt"])
    try await f.git.commit(summary: "Update", body: "")
    let pushing = ProgressRecords()
    try await f.git.push(progress: { await pushing.record($0) })
    #expect(await pushing.samples.contains { $0.phase == "Uploading" && $0.fraction == 1 })
    #expect(try await GitRunner.run(["show", "main:file.txt"], at: remote) == "updated\n")
}
