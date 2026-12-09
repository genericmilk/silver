import Foundation
import Testing
@testable import SilverCore

private struct Repo {
    let url: URL
    let git: GitRepository
    static func make() async throws -> Repo {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Silver Workflow \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await GitRepository.initialize(at: url)
        let git = GitRepository(url: url)
        for (key, value) in [("user.name", "Silver Tests"), ("user.email", "tests@silver.local"), ("commit.gpgsign", "false"), ("core.hooksPath", "/dev/null")] {
            _ = try await git.run(["config", key, value])
        }
        let repo = Repo(url: url, git: git)
        try await repo.commit("notes.txt", "one\ntwo\nthree\n", "First")
        return repo
    }
    func write(_ path: String, _ text: String) throws {
        try text.write(to: url.appendingPathComponent(path), atomically: true, encoding: .utf8)
    }
    func read(_ path: String) throws -> String { try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }
    func commit(_ path: String, _ text: String, _ message: String) async throws {
        try write(path, text)
        _ = try await git.run(["add", "--all"])
        _ = try await git.run(["commit", "-m", message])
    }
    func clean() { try? FileManager.default.removeItem(at: url) }
}

@Test func parsesHostedRemotes() {
    let ssh = HostedRepository.parse("git@github.com:owner/project.git")
    #expect(ssh == HostedRepository(host: "github.com", path: "owner/project"))
    #expect(HostedRepository.parse("https://user:token@GitHub.com/owner/project/") == HostedRepository(host: "github.com", path: "owner/project"))
    #expect(HostedRepository.parse("ssh://git@github.com:22/owner/project.git")?.path == "owner/project")
    #expect(HostedRepository.parse("https://gitlab.com/group/sub/project.git")?.path == "group/sub/project")
    #expect(HostedRepository.parse("/Users/me/project") == nil)
    #expect(HostedRepository.parse("file:///Users/me/project") == nil)
    let repo = HostedRepository(host: "github.com", path: "owner/project")
    #expect(repo.isGitHub)
    #expect(repo.newIssueURL.absoluteString == "https://github.com/owner/project/issues/new")
    #expect(repo.treeURL(branch: "feature/a#b").absoluteString == "https://github.com/owner/project/tree/feature/a%23b")
    #expect(repo.pullRequestURL(base: "main", head: "feature/x").absoluteString == "https://github.com/owner/project/compare/main...feature/x?expand=1")
}

@Test func renamesAndDeletesBranches() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.git.createBranch("feature")
    try await r.git.renameBranch("feature", to: "feature-renamed")
    #expect(try await r.git.load().branch == "feature-renamed")
    try await r.git.deleteBranch("feature-renamed", switchingTo: "main", deleteRemote: false)
    let snapshot = try await r.git.load()
    #expect(snapshot.branch == "main")
    #expect(!snapshot.branches.contains { $0.name == "feature-renamed" })
    #expect(snapshot.defaultBranch == GitDefaultBranch(name: "main", remoteRef: nil))
}

@Test func stashesAndRestoresPerBranch() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try r.write("notes.txt", "changed\n")
    try r.write("new.txt", "new\n")
    try await r.git.stashAll(branch: "main")
    var snapshot = try await r.git.load()
    #expect(snapshot.files.isEmpty)
    let stash = try #require(snapshot.stash)
    try await r.git.createBranch("other")
    #expect(try await r.git.load().stash == nil)
    try await r.git.switchBranch("main")
    try await r.git.restoreStash(stash)
    snapshot = try await r.git.load()
    #expect(snapshot.stash == nil)
    #expect(Set(snapshot.files.map(\.path)) == ["notes.txt", "new.txt"])
    _ = try await r.git.run(["stash", "push", "--include-untracked"])
    await #expect(throws: GitFailure.self) { try await r.git.stashAll(branch: "main") }
}

@Test func stashesAndRestoresCommits() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    await #expect(throws: GitFailure.self) { try await r.git.stashCommits(through: "HEAD", branch: "main") }
    try await r.commit("a.txt", "a\n", "Add a")
    try await r.commit("b.txt", "b\n", "Add b")
    let original = try await r.git.run(["rev-parse", "HEAD"])
    let older = try #require(try await r.git.load().commits.first { $0.subject == "Add a" })
    try r.write("notes.txt", "edited\n")
    #expect(try await r.git.stashCommits(through: older.id, branch: "main") == 2)
    var snapshot = try await r.git.load()
    #expect(snapshot.commits.map(\.subject) == ["First"])
    #expect(snapshot.files.map(\.path) == ["notes.txt"])
    let stashed = try #require(snapshot.stashedCommits)
    #expect(stashed.commits.map(\.subject) == ["Add b", "Add a"])
    await #expect(throws: GitFailure.self) { try await r.git.stashCommits(through: "HEAD", branch: "main") }
    #expect(try await r.git.load().stashedCommits != nil)

    // Untouched since stashing, the very same commits come back.
    #expect(try await r.git.restoreStashedCommits(stashed) == .merged)
    snapshot = try await r.git.load()
    #expect(try await r.git.run(["rev-parse", "HEAD"]) == original)
    #expect(snapshot.stashedCommits == nil)
    #expect(try r.read("notes.txt") == "edited\n")

    // After the branch moves on, they're replayed on top.
    _ = try await r.git.run(["checkout", "--", "notes.txt"])
    try await r.git.stashCommits(through: "HEAD", branch: "main")
    try await r.commit("c.txt", "c\n", "Add c")
    #expect(try await r.git.restoreStashedCommits(try #require(try await r.git.load().stashedCommits)) == .merged)
    #expect(try await r.git.load().commits.map(\.subject) == ["Add b", "Add c", "Add a", "First"])
}

@Test func stashedCommitsSurviveAbortedRestores() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.commit("notes.txt", "mine\n", "Mine")
    try await r.git.stashCommits(through: "HEAD", branch: "main")
    try await r.commit("notes.txt", "theirs\n", "Theirs")
    let stashed = try #require(try await r.git.load().stashedCommits)
    #expect(try await r.git.restoreStashedCommits(stashed) == .conflicts(["notes.txt"]))
    var snapshot = try await r.git.load()
    #expect(snapshot.operation == .cherryPick)
    #expect(snapshot.stashedCommits != nil)
    try await r.git.abortOperation(.cherryPick)
    snapshot = try await r.git.load()
    #expect(snapshot.commits.first?.subject == "Theirs")
    #expect(snapshot.stashedCommits == stashed)

    // Finishing the restore clears the stash.
    #expect(try await r.git.restoreStashedCommits(stashed) == .conflicts(["notes.txt"]))
    try await r.git.resolveConflict("notes.txt", using: .theirs)
    #expect(try await r.git.continueOperation(.cherryPick) == .merged)
    snapshot = try await r.git.load()
    #expect(snapshot.commits.map(\.subject) == ["Mine", "Theirs", "First"])
    #expect(snapshot.stashedCommits == nil)
}

@Test func refusesToStashPushedOrConflictingCommits() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    let remote = r.url.appendingPathExtension("remote")
    defer { try? FileManager.default.removeItem(at: remote) }
    _ = try await GitRunner.run(["init", "--bare", "-q", remote.path], at: r.url)
    _ = try await r.git.run(["remote", "add", "origin", remote.path])
    try await r.commit("a.txt", "a\n", "Pushed")
    _ = try await r.git.run(["push", "-q", "-u", "origin", "main"])
    await #expect(throws: GitFailure.self) { try await r.git.stashCommits(through: "HEAD", branch: "main") }
    try await r.commit("a.txt", "local\n", "Local")
    try r.write("a.txt", "uncommitted\n")
    await #expect(throws: GitFailure.self) { try await r.git.stashCommits(through: "HEAD", branch: "main") }
    let snapshot = try await r.git.load()
    #expect(snapshot.commits.first?.subject == "Local")
    #expect(snapshot.stashedCommits == nil)
    #expect(try r.read("a.txt") == "uncommitted\n")
}

@Test func mergesSquashesAndComparesBranches() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.git.createBranch("feature")
    try await r.commit("feature.txt", "a\n", "Feature one")
    try await r.commit("feature.txt", "a\nb\n", "Feature two")
    try await r.git.switchBranch("main")
    let comparison = try await r.git.compare(with: "feature")
    #expect(comparison.behind.map(\.subject) == ["Feature two", "Feature one"])
    #expect(comparison.ahead.isEmpty)
    #expect(await r.git.commitCount(from: "HEAD", to: "feature") == 2)
    #expect(try await r.git.merge("feature", squash: true) == .merged)
    var snapshot = try await r.git.load()
    #expect(snapshot.commits.count == 2)
    #expect(snapshot.commits[0].parents.count == 1)
    #expect(try r.read("feature.txt") == "a\nb\n")
    #expect(try await r.git.merge("feature") == .merged)
    snapshot = try await r.git.load()
    #expect(snapshot.commits[0].parents.count == 2)
    #expect(try await r.git.merge("feature") == .upToDate)
}

@Test func resolvesMergeConflicts() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.git.createBranch("feature")
    try await r.commit("notes.txt", "one\nfeature\nthree\n", "Feature edit")
    try await r.git.switchBranch("main")
    try await r.commit("notes.txt", "one\nmain\nthree\n", "Main edit")
    #expect(try await r.git.merge("feature") == .conflicts(["notes.txt"]))
    var snapshot = try await r.git.load()
    #expect(snapshot.operation == .merge)
    await #expect(throws: GitFailure.self) { _ = try await r.git.continueOperation(.merge) }
    await #expect(throws: GitFailure.self) { try await r.git.markResolved("notes.txt") }
    try await r.git.resolveConflict("notes.txt", using: .theirs)
    #expect(try r.read("notes.txt") == "one\nfeature\nthree\n")
    #expect(try await r.git.continueOperation(.merge) == .merged)
    snapshot = try await r.git.load()
    #expect(snapshot.operation == nil)
    #expect(snapshot.commits[0].parents.count == 2)
}

@Test func abortsAndContinuesRebase() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.git.createBranch("feature")
    try await r.commit("notes.txt", "one\nfeature\nthree\n", "Feature edit")
    try await r.commit("extra.txt", "extra\n", "Feature extra")
    try await r.git.switchBranch("main")
    try await r.commit("notes.txt", "one\nmain\nthree\n", "Main edit")
    try await r.git.switchBranch("feature")
    #expect(try await r.git.rebase(onto: "main") == .conflicts(["notes.txt"]))
    #expect(try await r.git.load().operation == .rebase)
    try await r.git.abortOperation(.rebase)
    #expect(try await r.git.load().operation == nil)
    #expect(try r.read("notes.txt") == "one\nfeature\nthree\n")

    #expect(try await r.git.rebase(onto: "main") == .conflicts(["notes.txt"]))
    try r.write("notes.txt", "one\nboth\nthree\n")
    try await r.git.markResolved("notes.txt")
    #expect(try await r.git.continueOperation(.rebase) == .merged)
    let snapshot = try await r.git.load()
    #expect(snapshot.operation == nil)
    #expect(snapshot.commits.prefix(3).map(\.subject) == ["Feature extra", "Feature edit", "Main edit"])
}

@Test func squashConflictCanBeAborted() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    try await r.git.createBranch("feature")
    try await r.commit("notes.txt", "one\nfeature\nthree\n", "Feature edit")
    try await r.git.switchBranch("main")
    try await r.commit("notes.txt", "one\nmain\nthree\n", "Main edit")
    #expect(try await r.git.merge("feature", squash: true) == .conflicts(["notes.txt"]))
    #expect(try await r.git.load().operation == .squash)
    try await r.git.abortOperation(.squash)
    let snapshot = try await r.git.load()
    #expect(snapshot.operation == nil)
    #expect(snapshot.files.isEmpty)
}

@Test func worktreesAndSettings() async throws {
    let r = try await Repo.make()
    defer { r.clean() }
    let destination = r.url.deletingLastPathComponent().appendingPathComponent("Silver Worktree \(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: destination) }
    try await r.git.addWorktree(at: destination, branch: "side", createBranch: true, base: "main")
    #expect(try await GitRepository(url: destination).load().branch == "side")

    try await r.git.setRemote(name: "origin", url: "git@github.com:owner/project.git")
    #expect(try await r.git.load().hosted == HostedRepository(host: "github.com", path: "owner/project"))
    try await r.git.setRemote(name: "origin", url: "https://github.com/owner/renamed.git")
    #expect(try await r.git.remotes() == [GitRemote(name: "origin", url: "https://github.com/owner/renamed.git")])
    try await r.git.setLocalConfig("user.name", "Someone Else")
    #expect(await r.git.localConfig("user.name") == "Someone Else")
    try await r.git.setLocalConfig("user.name", "")
    #expect(await r.git.localConfig("user.name") == nil)
    try await r.git.setIgnoreFile("build/\n")
    #expect(try await r.git.ignoreFile() == "build/\n")
}
