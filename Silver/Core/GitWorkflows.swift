import Foundation

/// A multi-step Git operation that stopped part way, usually to let conflicts be resolved.
public enum GitOperation: String, Sendable, Hashable {
    case merge, squash, rebase, cherryPick, revert
    public var title: String {
        switch self {
        case .merge: "Merge in progress"
        case .squash: "Squash merge in progress"
        case .rebase: "Rebase in progress"
        case .cherryPick: "Cherry-pick in progress"
        case .revert: "Revert in progress"
        }
    }
    public var continueTitle: String {
        switch self {
        case .merge: "Commit Merge"
        case .squash: "Commit Squash"
        case .rebase: "Continue Rebase"
        case .cherryPick: "Continue Cherry-pick"
        case .revert: "Continue Revert"
        }
    }
    public var abortTitle: String {
        switch self {
        case .merge: "Abort Merge"
        case .squash: "Abort Squash"
        case .rebase: "Abort Rebase"
        case .cherryPick: "Abort Cherry-pick"
        case .revert: "Abort Revert"
        }
    }
}

/// Work put aside with Stash All Changes. Silver keeps one visible entry per branch.
public struct GitStashEntry: Hashable, Sendable {
    public let hash: String
    public let date: Date
}

/// Commits taken off a branch with Stash Commits. They wait on Silver's own refs, with their
/// messages and authors intact, until they are put back on top of the branch.
public struct GitStashedCommits: Hashable, Sendable {
    public let branch: String
    /// The commit the stashed ones were built on.
    public let base: String
    public let tip: String
    /// Newest first.
    public let commits: [GitCommit]
}

/// The branch a repository treats as its main line, preferring the remote's copy.
public struct GitDefaultBranch: Hashable, Sendable {
    public let name: String
    /// The remote-tracking ref, such as "origin/main", when the repository has a remote.
    public let remoteRef: String?
    public var mergeRef: String { remoteRef ?? name }
}

public enum GitMergeOutcome: Sendable, Equatable {
    case merged, upToDate
    case conflicts([String])
}

public enum GitConflictChoice: Sendable { case ours, theirs }

public struct GitComparison: Sendable {
    public let branch: String
    /// Commits on the current branch that the compared branch doesn't have.
    public let ahead: [GitCommit]
    /// Commits on the compared branch that the current branch doesn't have.
    public let behind: [GitCommit]
}

public struct GitRemote: Hashable, Sendable, Identifiable {
    public let name: String
    public let url: String
    public var id: String { name }
}

extension GitRepository {
    static let stashMessagePrefix = "Silver: stashed changes on "
    private static let historyFormat = ["log", "-n", "500", "-z", "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%b%x00%D"]

    // MARK: State

    func gitDirectory() async throws -> URL {
        URL(fileURLWithPath: try await run(["rev-parse", "--absolute-git-dir"]).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The operation waiting to be continued or aborted. A squash has no marker of its own beyond its
    /// message file, which can outlive it, so it only counts while conflicts remain.
    public func operation(hasConflicts: Bool) async -> GitOperation? {
        guard let directory = try? await gitDirectory() else { return nil }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
        if exists("rebase-merge") || exists("rebase-apply") { return .rebase }
        if exists("MERGE_HEAD") { return .merge }
        if exists("CHERRY_PICK_HEAD") { return .cherryPick }
        if exists("REVERT_HEAD") { return .revert }
        if hasConflicts && exists("SQUASH_MSG") { return .squash }
        return nil
    }

    public func remotes() async throws -> [GitRemote] {
        var result: [GitRemote] = []
        for name in try await run(["remote"]).split(separator: "\n").map(String.init) {
            let url = (try? await run(["remote", "get-url", name]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.append(GitRemote(name: name, url: url))
        }
        return result
    }

    /// origin when it exists, otherwise the first remote.
    func primaryRemote(_ names: [String]) -> String? { names.contains("origin") ? "origin" : names.first }

    public func defaultBranch(remote: String?, branches: [GitBranch]) async -> GitDefaultBranch? {
        let names = Set(branches.map(\.name))
        if let remote {
            if let ref = try? await run(["symbolic-ref", "--quiet", "--short", "refs/remotes/\(remote)/HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines),
               ref.hasPrefix(remote + "/") {
                return GitDefaultBranch(name: String(ref.dropFirst(remote.count + 1)), remoteRef: ref)
            }
            for name in ["main", "master"] where names.contains("\(remote)/\(name)") {
                return GitDefaultBranch(name: name, remoteRef: "\(remote)/\(name)")
            }
        }
        for name in ["main", "master"] where branches.contains(where: { !$0.remote && $0.name == name }) {
            return GitDefaultBranch(name: name, remoteRef: nil)
        }
        return nil
    }

    public func hostedRepository(remote: String?) async -> HostedRepository? {
        guard let remote, let address = try? await run(["remote", "get-url", remote]) else { return nil }
        return HostedRepository.parse(address)
    }

    func conflictedPaths() async -> [String] {
        ((try? await run(["diff", "--name-only", "--diff-filter=U", "-z"])) ?? "").split(separator: "\0").map(String.init)
    }

    func stagedPaths() async throws -> [String] {
        try await run(["diff", "--cached", "--name-only", "-z"]).split(separator: "\0").map(String.init)
    }

    public func commitCount(from base: String, to head: String) async -> Int? {
        Int((try? await run(["rev-list", "--count", base + ".." + head, "--"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    private func isAncestor(_ ref: String, of other: String) async -> Bool {
        (try? await run(["merge-base", "--is-ancestor", ref, other])) != nil
    }

    private func requireRef(_ ref: String) throws {
        guard !ref.isEmpty, !ref.hasPrefix("-") else { throw GitFailure("Choose a branch first.") }
    }

    // MARK: Branches

    public func renameBranch(_ old: String, to new: String) async throws {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("-") else { throw GitFailure("Enter a valid branch name.") }
        try requireRef(old)
        _ = try await run(["check-ref-format", "--branch", name])
        _ = try await run(["branch", "-m", old, name])
    }

    /// Deletes a local branch, first moving to `fallback` if it's checked out. With `deleteRemote`,
    /// the branch it tracks is removed from its remote too.
    public func deleteBranch(_ name: String, switchingTo fallback: String?, deleteRemote: Bool) async throws {
        try requireRef(name)
        var remoteTarget: (remote: String, branch: String)?
        if deleteRemote,
           let remote = try? await run(["config", "--get", "branch.\(name).remote"]).trimmingCharacters(in: .whitespacesAndNewlines),
           let merge = try? await run(["config", "--get", "branch.\(name).merge"]).trimmingCharacters(in: .whitespacesAndNewlines),
           !remote.isEmpty, remote != ".", merge.hasPrefix("refs/heads/") {
            remoteTarget = (remote, String(merge.dropFirst("refs/heads/".count)))
        }
        let current = try? await run(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if current == name {
            guard let fallback, fallback != name else { throw GitFailure("Switch to another branch before deleting this one.") }
            try await switchBranch(fallback)
        }
        _ = try await run(["branch", "-D", name])
        if let remoteTarget { _ = try await run(["push", "--porcelain", remoteTarget.remote, "--delete", remoteTarget.branch]) }
    }

    // MARK: Stash

    public func silverStash(on branch: String) async -> GitStashEntry? {
        guard let list = try? await run(["stash", "list", "--format=%H%x09%ct%x09%gs"]) else { return nil }
        for line in list.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard fields.count == 3, fields[2].hasSuffix(Self.stashMessagePrefix + branch) else { continue }
            return GitStashEntry(hash: fields[0], date: Date(timeIntervalSince1970: Double(fields[1]) ?? 0))
        }
        return nil
    }

    public func stashAll(branch: String) async throws {
        let before = try await run(["stash", "list", "--format=%H"])
        _ = try await run(["stash", "push", "--include-untracked", "-m", Self.stashMessagePrefix + branch])
        guard try await run(["stash", "list", "--format=%H"]) != before else { throw GitFailure("There were no changes to stash.") }
    }

    /// Brings stashed work back and removes the stash once it applied cleanly.
    public func restoreStash(_ entry: GitStashEntry) async throws {
        do { _ = try await run(["stash", "apply", "--index", entry.hash]) }
        catch {
            // Staged changes that no longer apply are refused before anything is touched; retry without them.
            guard error.localizedDescription.contains("--index") || error.localizedDescription.contains("Conflicts in index") else {
                throw GitFailure("The stashed changes couldn’t be restored cleanly. They are still stashed, so nothing is lost.\n\n" + error.localizedDescription)
            }
            do { _ = try await run(["stash", "apply", entry.hash]) }
            catch { throw GitFailure("The stashed changes couldn’t be restored cleanly. They are still stashed, so nothing is lost.\n\n" + error.localizedDescription) }
        }
        try await dropStash(entry.hash)
    }

    public func discardStash(_ entry: GitStashEntry) async throws { try await dropStash(entry.hash) }

    // MARK: Stashed commits

    private static func stashedCommitsRef(_ kind: String, _ branch: String) -> String { "refs/silver/stashed-commits/\(kind)/\(branch)" }

    private func resolve(_ ref: String) async -> String? {
        let hash = (try? await run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"]))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return hash?.isEmpty == false ? hash : nil
    }

    private func deleteStashedCommitRefs(_ branch: String, kinds: [String] = ["tip", "base", "restoring"]) async {
        for kind in kinds { _ = try? await run(["update-ref", "-d", Self.stashedCommitsRef(kind, branch)]) }
    }

    /// The commits stashed on `branch`. A restore that stopped for conflicts is settled here once it
    /// finishes: the stash goes away if the branch moved on, and stays if the restore was aborted.
    public func stashedCommits(on branch: String) async -> GitStashedCommits? {
        guard let tip = await resolve(Self.stashedCommitsRef("tip", branch)),
              let base = await resolve(Self.stashedCommitsRef("base", branch)) else { return nil }
        if let before = await resolve(Self.stashedCommitsRef("restoring", branch)),
           await operation(hasConflicts: !(await conflictedPaths()).isEmpty) != .cherryPick {
            if await resolve("HEAD") != before {
                await deleteStashedCommitRefs(branch)
                return nil
            }
            await deleteStashedCommitRefs(branch, kinds: ["restoring"])
        }
        let commits = GitParser.history((try? await run(Self.historyFormat + [base + ".." + tip, "--"])) ?? "")
        return GitStashedCommits(branch: branch, base: base, tip: tip, commits: commits)
    }

    /// Takes `commit` and every newer commit off `branch`, keeping uncommitted changes in place.
    /// Returns how many commits were stashed.
    @discardableResult
    public func stashCommits(through commit: String, branch: String) async throws -> Int {
        try requireRef(commit)
        try await requireNoOperation()
        guard await stashedCommits(on: branch) == nil else {
            throw GitFailure("\(branch) already has stashed commits. Restore or discard them first.")
        }
        guard let tip = await resolve("HEAD"), await isAncestor(commit, of: tip) else { throw GitFailure("That commit isn’t on \(branch).") }
        guard let base = await resolve(commit + "^") else { throw GitFailure("The first commit in a repository can’t be stashed.") }
        if let upstream = await upstream(), await isAncestor(commit, of: upstream) {
            throw GitFailure("That commit is already on \(upstream). Only commits you haven’t pushed can be stashed.")
        }
        guard try await run(["rev-list", "--merges", base + ".." + tip, "--"]).isEmpty else {
            throw GitFailure("Merge commits can’t be stashed. Choose a commit newer than the last merge.")
        }
        await deleteStashedCommitRefs(branch) // Leftovers of an incomplete stash.
        let tipRef = Self.stashedCommitsRef("tip", branch), baseRef = Self.stashedCommitsRef("base", branch)
        _ = try await run(["update-ref", "-m", "Silver: stash commits on \(branch)", tipRef, tip, ""])
        _ = try await run(["update-ref", "-m", "Silver: stash commits on \(branch)", baseRef, base, ""])
        do { _ = try await run(["reset", "--keep", base]) }
        catch {
            await deleteStashedCommitRefs(branch)
            throw GitFailure("Your uncommitted changes touch files these commits change. Commit or stash them first.\n\n" + error.localizedDescription)
        }
        return await commitCount(from: base, to: tip) ?? 0
    }

    /// Replays stashed commits on top of the branch, unchanged when the branch hasn't moved since.
    public func restoreStashedCommits(_ stashed: GitStashedCommits) async throws -> GitMergeOutcome {
        try await requireNoOperation()
        guard let head = await resolve("HEAD") else { throw GitFailure("Switch to \(stashed.branch) first.") }
        let restoringRef = Self.stashedCommitsRef("restoring", stashed.branch)
        _ = try await run(["update-ref", restoringRef, head])
        do { _ = try await run(["cherry-pick", "--ff", stashed.base + ".." + stashed.tip]) }
        catch {
            let conflicts = await conflictedPaths()
            // The stash stays until the cherry-pick is continued (and cleared) or aborted (and kept).
            if !conflicts.isEmpty { return .conflicts(conflicts) }
            if await operation(hasConflicts: false) == .cherryPick { _ = try? await run(["cherry-pick", "--abort"]) }
            await deleteStashedCommitRefs(stashed.branch, kinds: ["restoring"])
            throw GitFailure("The stashed commits couldn’t be restored. They are still stashed, so nothing is lost.\n\n" + error.localizedDescription)
        }
        await deleteStashedCommitRefs(stashed.branch)
        return .merged
    }

    public func discardStashedCommits(_ stashed: GitStashedCommits) async throws {
        await deleteStashedCommitRefs(stashed.branch)
    }

    // MARK: Merge, squash and rebase

    public func merge(_ ref: String, squash: Bool = false) async throws -> GitMergeOutcome {
        try requireRef(ref)
        try await requireNoOperation()
        if await isAncestor(ref, of: "HEAD") { return .upToDate }
        if squash, !(try await stagedPaths()).isEmpty {
            throw GitFailure("Commit or unstage your staged changes before squashing a branch into this one.")
        }
        do { _ = try await run(squash ? ["merge", "--squash", ref] : ["merge", "--no-edit", ref]) }
        catch {
            let conflicts = await conflictedPaths()
            if !conflicts.isEmpty { return .conflicts(conflicts) }
            throw error
        }
        if squash {
            guard !(try await stagedPaths()).isEmpty else { return .upToDate }
            _ = try await run(["commit", "--no-edit"])
        }
        return .merged
    }

    public func rebase(onto ref: String) async throws -> GitMergeOutcome {
        try requireRef(ref)
        try await requireNoOperation()
        guard try await changeCount() == 0 else { throw GitFailure("Commit or stash your changes before rebasing.") }
        if await isAncestor(ref, of: "HEAD") { return .upToDate }
        do { _ = try await run(["rebase", ref]) }
        catch {
            let conflicts = await conflictedPaths()
            if !conflicts.isEmpty { return .conflicts(conflicts) }
            throw error
        }
        return .merged
    }

    private func requireNoOperation() async throws {
        if let operation = await operation(hasConflicts: !(await conflictedPaths()).isEmpty) {
            throw GitFailure("Finish or abort the current operation first (\(operation.title.lowercased())).")
        }
    }

    public func abortOperation(_ operation: GitOperation) async throws {
        switch operation {
        case .merge: _ = try await run(["merge", "--abort"])
        case .rebase: _ = try await run(["rebase", "--abort"])
        case .cherryPick: _ = try await run(["cherry-pick", "--abort"])
        case .revert: _ = try await run(["revert", "--abort"])
        case .squash:
            _ = try await run(["reset", "--merge"])
            try? FileManager.default.removeItem(at: try await gitDirectory().appendingPathComponent("SQUASH_MSG"))
        }
    }

    /// Commits a resolved merge or squash, or carries a rebase, cherry-pick or revert on to the
    /// next step. Returns the conflicts of that next step if it stops again.
    public func continueOperation(_ operation: GitOperation) async throws -> GitMergeOutcome {
        let remaining = await conflictedPaths()
        guard remaining.isEmpty else { throw GitFailure("Resolve every conflicted file first:\n\n" + remaining.joined(separator: "\n")) }
        let command: String
        switch operation {
        case .merge, .squash:
            _ = try await run(["commit", "--no-edit"])
            return .merged
        case .rebase: command = "rebase"
        case .cherryPick: command = "cherry-pick"
        case .revert: command = "revert"
        }
        var skipped = false
        while true {
            do {
                _ = try await run([command, skipped ? "--skip" : "--continue"])
                return .merged
            } catch {
                let conflicts = await conflictedPaths()
                if !conflicts.isEmpty { return .conflicts(conflicts) }
                // A step whose changes are already present leaves nothing to commit; skip it once.
                let message = error.localizedDescription
                if !skipped, message.contains("--skip") || message.contains("nothing to commit") || message.contains("is now empty") {
                    skipped = true
                    continue
                }
                throw error
            }
        }
    }

    public func resolveConflict(_ path: String, using choice: GitConflictChoice) async throws {
        do {
            _ = try await run(["--literal-pathspecs", "checkout", choice == .ours ? "--ours" : "--theirs", "--", path])
            _ = try await run(["--literal-pathspecs", "add", "--", path])
        } catch {
            // The chosen side deleted the file, so resolving with it means deleting it.
            guard error.localizedDescription.contains("does not have") else { throw error }
            _ = try await run(["--literal-pathspecs", "rm", "--quiet", "--", path])
        }
    }

    public func markResolved(_ path: String) async throws {
        if let text = try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8),
           text.hasPrefix("<<<<<<< ") || text.contains("\n<<<<<<< ") || text.contains("\n>>>>>>> ") {
            throw GitFailure("“\((path as NSString).lastPathComponent)” still contains conflict markers. Edit it to keep the lines you want, then mark it as resolved.")
        }
        _ = try await run(["--literal-pathspecs", "add", "--all", "--", path])
    }

    // MARK: Pushing

    /// Replaces the remote branch, but only if it is still where this repository last saw it.
    public func forcePush(progress: (@Sendable (GitTransferProgress) async -> Void)? = nil) async throws {
        guard await upstream() != nil else { throw GitFailure("This branch isn’t on a remote yet. Push it normally to publish it.") }
        var output: (@Sendable (String) async -> Void)?
        if let progress {
            output = { line in if let sample = GitTransferProgress.parse(line) { await progress(sample) } }
            await progress(GitTransferProgress())
        }
        _ = try await GitRunner.run(["push", "--porcelain", "--progress", "--force-with-lease"], at: url, progress: output)
    }

    // MARK: Comparing

    public func compare(with ref: String) async throws -> GitComparison {
        try requireRef(ref)
        let ahead = GitParser.history(try await run(Self.historyFormat + [ref + "..HEAD", "--"]))
        let behind = GitParser.history(try await run(Self.historyFormat + ["HEAD.." + ref, "--"]))
        return GitComparison(branch: ref, ahead: ahead, behind: behind)
    }

    /// What a pull request from the current branch into `base` would contain.
    public func pullRequestPreview(base: String) async throws -> (commits: [GitCommit], diff: String) {
        try requireRef(base)
        let commits = GitParser.history(try await run(Self.historyFormat + [base + "..HEAD", "--"]))
        let diff = try await run(["diff", "--no-ext-diff", "--no-textconv", "--unified=3", base + "...HEAD", "--"])
        return (commits, diff.count > 3_000_000 ? String(diff.prefix(3_000_000)) : diff)
    }

    // MARK: Worktrees

    public func addWorktree(at destination: URL, branch: String, createBranch: Bool, base: String?) async throws {
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("-") else { throw GitFailure("Enter a valid branch name.") }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw GitFailure("Something already exists at \(destination.path).") }
        if createBranch {
            _ = try await run(["check-ref-format", "--branch", name])
            if let base { try requireRef(base) }
            _ = try await run(["worktree", "add", "-b", name, destination.path] + (base.map { [$0] } ?? []))
        } else {
            _ = try await run(["worktree", "add", destination.path, name])
        }
    }

    // MARK: Settings

    public func setRemote(name: String, url address: String) async throws {
        let remote = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remote.isEmpty, !remote.hasPrefix("-"), !value.hasPrefix("-") else { throw GitFailure("Enter a valid remote.") }
        let existing = try await run(["remote"]).split(separator: "\n").map(String.init)
        if value.isEmpty {
            if existing.contains(remote) { _ = try await run(["remote", "remove", remote]) }
        } else if existing.contains(remote) {
            _ = try await run(["remote", "set-url", remote, value])
        } else {
            _ = try await run(["remote", "add", remote, value])
        }
    }

    public func localConfig(_ key: String) async -> String? {
        (try? await run(["config", "--local", "--get", key]))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An empty value removes the repository's own setting, so the global one applies again.
    public func setLocalConfig(_ key: String, _ value: String) async throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            if await localConfig(key) != nil { _ = try await run(["config", "--local", "--unset-all", key]) }
        } else {
            _ = try await run(["config", "--local", key, trimmed])
        }
    }

    public func ignoreFile() async throws -> String {
        let file = try await root().appendingPathComponent(".gitignore")
        return (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    public func setIgnoreFile(_ text: String) async throws {
        let file = try await root().appendingPathComponent(".gitignore")
        if text.isEmpty && !FileManager.default.fileExists(atPath: file.path) { return }
        try text.write(to: file, atomically: true, encoding: .utf8)
    }
}
