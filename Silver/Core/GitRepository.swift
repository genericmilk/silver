import Foundation

public struct GitRepository: Sendable {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func run(_ arguments: [String]) async throws -> String {
        try await GitRunner.run(arguments, at: url)
    }

    public func root() async throws -> URL {
        let path = try await run(["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Reads the whole repository state. `stage` hears a short description of each step as it
    /// starts, so slow repositories can show what they are waiting on.
    public func load(stage: (@Sendable (String) async -> Void)? = nil) async throws -> RepositorySnapshot {
        await stage?("Finding repository…")
        let root = try await root()
        let branch: String
        do { branch = try await run(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines) }
        catch { branch = "Detached HEAD" }
        return try await snapshot(root: root, branch: branch, stage: stage)
    }

    /// How many files have uncommitted changes, without loading the rest of the snapshot.
    public func changeCount() async throws -> Int {
        GitParser.status(try await run(["status", "--porcelain=v1", "-z", "--untracked-files=all"])).count
    }

    private func snapshot(root: URL, branch: String, stage: (@Sendable (String) async -> Void)?) async throws -> RepositorySnapshot {
        await stage?("Scanning working tree…")
        let status = try await run(["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        await stage?("Reading branches…")
        let branches = try await run(["for-each-ref", "--sort=-committerdate", "--format=%(refname:short)%09%(HEAD)%09%(refname)%09%(upstream:short)", "refs/heads", "refs/remotes"])
        let hasHead = (try? await run(["rev-parse", "--verify", "HEAD"])) != nil
        await stage?("Reading history…")
        let history = hasHead ? try await run(["log", "-n", "500", "-z", "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%s%x00%b%x00%D"]) : ""
        let tracking = (try? await run(["rev-list", "--left-right", "--count", "HEAD...@{upstream}"])) ?? "0\t0"
        let counts = tracking.split(whereSeparator: { $0.isWhitespace }).compactMap { Int($0) }
        await stage?("Listing changed files…")
        let files = GitParser.status(status)
        let branchList = GitParser.branches(branches)
        await stage?("Checking stash and remote…")
        let remote = primaryRemote(((try? await run(["remote"])) ?? "").split(separator: "\n").map(String.init))
        return RepositorySnapshot(root: root, branch: branch, commits: GitParser.history(history), branches: branchList, files: files, ahead: counts.first ?? 0, behind: counts.last ?? 0,
                                  operation: await operation(hasConflicts: files.contains(where: \.isConflicted)),
                                  stash: await silverStash(on: branch),
                                  stashedCommits: await stashedCommits(on: branch),
                                  defaultBranch: await defaultBranch(remote: remote, branches: branchList),
                                  hosted: await hostedRepository(remote: remote))
    }

    public func stage(_ file: GitFile) async throws {
        try await stage([file])
    }

    /// Stages many files with a single Git process. `update-index` reads exact paths from
    /// stdin, so it neither spawns a process per file nor matches every path against every
    /// pathspec the way `git add` does: tens of thousands of files take seconds, not minutes.
    /// Like `git add` it runs clean filters (LFS included) and resolves conflicted entries; with
    /// `--remove` it stages deletions and skips paths that are gone from both disk and index.
    public func stage(_ files: [GitFile]) async throws {
        var seen = Set<String>()
        var paths: [String] = []
        for file in files {
            for path in [file.path] + (file.indexStatus != "R" ? file.originalPath.map { [$0] } ?? [] : []) where seen.insert(path).inserted {
                paths.append(path)
            }
        }
        // An untracked nested repository is listed as a directory, which `update-index` ignores;
        // `git add` records those as gitlinks, as before.
        let directories = paths.filter { $0.hasSuffix("/") }
        let plain = paths.filter { !$0.hasSuffix("/") }
        if !plain.isEmpty {
            // Writing thousands of loose objects costs far more than hashing them. Past a few
            // hundred files, a threshold of one byte streams every unfiltered blob into a single
            // pack instead; filtered files (LFS, line endings) still take Git's normal path.
            let bulk = plain.count >= 200 ? ["-c", "core.bigFileThreshold=1"] : []
            _ = try await GitRunner.run(bulk + ["update-index", "--add", "--remove", "-z", "--stdin"], at: url, input: nulSeparated(plain))
        }
        if !directories.isEmpty {
            _ = try await run(["--literal-pathspecs", "add", "--"] + directories)
        }
    }

    private func nulSeparated(_ paths: [String]) -> Data {
        Data(paths.joined(separator: "\0").utf8)
    }

    /// Selected files the change list shows as present that are no longer on disk, usually
    /// because they were deleted, moved or renamed after the list was loaded.
    public func vanishedFiles(_ files: [GitFile]) async throws -> [VanishedFile] {
        let paths = files.filter { $0.indexStatus != "D" && $0.worktreeStatus != "D" && !existsOnDisk($0.path) }.map(\.path)
        guard !paths.isEmpty else { return [] }
        let tracked = try await pathsInHead(paths)
        return paths.map { VanishedFile(path: $0, trackedInHead: tracked.contains($0)) }
    }

    /// Describes the file behind a "pathspec did not match" failure, if that is what the error is.
    public func vanishedFile(from error: Error) async -> VanishedFile? {
        guard let path = GitParser.unmatchedPathspec(error.localizedDescription) else { return nil }
        let tracked = (try? await pathsInHead([path])) ?? []
        return VanishedFile(path: path, trackedInHead: tracked.contains(path))
    }

    /// Brings files back from the last commit, replacing any staged or working changes to them.
    public func restoreFromHead(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        _ = try await run(["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths)
    }

    private func pathsInHead(_ paths: [String]) async throws -> Set<String> {
        guard (try? await run(["rev-parse", "--verify", "HEAD"])) != nil else { return [] }
        return Set(try await run(["--literal-pathspecs", "ls-tree", "-z", "--name-only", "HEAD", "--"] + paths).split(separator: "\0").map(String.init))
    }

    /// True for anything at the path, including a symbolic link whose target is missing.
    private func existsOnDisk(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(path).path)) != nil
    }

    public func unstage(_ file: GitFile) async throws {
        try await unstage([file])
    }

    /// Unstages many files with one Git process, passing the paths on stdin so large selections
    /// never run into the argument length limit.
    public func unstage(_ files: [GitFile]) async throws {
        let paths = Array(Set(files.flatMap { [$0.path] + ($0.originalPath.map { [$0] } ?? []) })).sorted()
        guard !paths.isEmpty else { return }
        let command = (try? await run(["rev-parse", "--verify", "HEAD"])) != nil ? ["restore", "--staged"] : ["rm", "--cached", "--quiet"]
        _ = try await GitRunner.run(["--literal-pathspecs"] + command + ["--pathspec-from-file=-", "--pathspec-file-nul"], at: url, input: nulSeparated(paths))
    }

    public func commit(summary: String, body: String) async throws {
        let title = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw GitFailure("Write a commit summary first.") }
        let message = body.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await run(["commit", "-m", message.isEmpty ? title : title + "\n\n" + message])
    }

    public func commit(files: [GitFile], summary: String, body: String) async throws {
        let title = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw GitFailure("Write a commit summary first.") }
        guard !files.isEmpty else { throw GitFailure("Choose at least one file to commit.") }
        let paths = Array(Set(files.flatMap { [$0.path] + ($0.originalPath.map { [$0] } ?? []) })).sorted()
        try await stage(files)
        let description = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = description.isEmpty ? title : title + "\n\n" + description
        // When the index holds nothing beyond the selection, a plain commit records exactly what
        // `--only` would, without matching every index entry against every selected path, which is
        // slow for very large selections. A selected path that is gone from disk without a staged
        // deletion vanished after loading; `--only` reports it so the user can choose what to do.
        let selected = Set(paths.map(Self.trimmingSlash))
        let staged = Set(try await run(["diff", "--cached", "--name-only", "--no-renames", "-z"]).split(separator: "\0").map { Self.trimmingSlash(String($0)) })
        let unaccounted = paths.contains { !staged.contains(Self.trimmingSlash($0)) && !existsOnDisk($0) }
        if !unaccounted && staged.isSubset(of: selected) {
            _ = try await run(["commit", "-m", message])
        } else {
            _ = try await GitRunner.run(["--literal-pathspecs", "commit", "--only", "-m", message, "--pathspec-from-file=-", "--pathspec-file-nul"], at: url, input: nulSeparated(paths))
        }
    }

    private static func trimmingSlash(_ path: String) -> String {
        path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    public func changesDiff(file: GitFile, context: Int = 20) async throws -> String {
        if file.isUntracked { return try await diff(file: file, staged: false) }
        if (try? await run(["rev-parse", "--verify", "HEAD"])) == nil {
            if file.worktreeStatus == "D" { return "" }
            return try await newFileDiff(path: file.path)
        }
        let paths = [file.path] + (file.originalPath.map { [$0] } ?? [])
        return try await run(["--literal-pathspecs", "diff", "HEAD", "--no-ext-diff", "--no-textconv", "--unified=\(context)", "--"] + paths)
    }

    public func selectedDiff(files: [GitFile]) async throws -> String {
        // Every selected file is included (each capped) so the commit writer sees the whole
        // change; CommitPrompt shares the model's budget between them.
        var output = ""
        for file in files {
            let patch = try await changesDiff(file: file, context: 3)
            output += String(patch.prefix(20_000)) + "\n"
            if output.count > 400_000 { break }
        }
        return output
    }

    public func diff(file: GitFile, staged: Bool) async throws -> String {
        if file.isUntracked {
            return try await newFileDiff(path: file.path)
        }
        return try await run(["--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv", "--unified=20"] + (staged ? ["--cached"] : []) + ["--", file.path])
    }

    private func newFileDiff(path: String) async throws -> String {
            let fileURL = url.appendingPathComponent(path)
            let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { return "Symbolic link → " + (try FileManager.default.destinationOfSymbolicLink(atPath: fileURL.path)) }
            guard (values.fileSize ?? 0) <= 1_000_000 else { return "This file is too large to preview." }
            let data = try Data(contentsOf: fileURL)
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return "Binary file" }
            var lines = text.components(separatedBy: "\n")
            if text.hasSuffix("\n") { lines.removeLast() }
            if text.isEmpty { lines = [] }
            return "diff --git a/\(path) b/\(path)\n--- /dev/null\n+++ b/\(path)\n@@ -0,0 +1,\(lines.count) @@\n" + lines.map { "+" + $0 }.joined(separator: "\n") + (text.hasSuffix("\n") || text.isEmpty ? "\n" : "\n\\ No newline at end of file\n")
    }

    public func stagedDiff() async throws -> String {
        try await run(["diff", "--cached", "--no-ext-diff", "--no-textconv", "--unified=3"])
    }

    public func files(in commit: GitCommit) async throws -> [CommitFile] {
        GitParser.commitFiles(try await run(["diff-tree", "--root", "--first-parent", "-m", "-M", "--no-commit-id", "--name-status", "-r", "-z", commit.id]))
    }

    public func diff(commit: GitCommit, path: String? = nil) async throws -> String {
        var args = ["--literal-pathspecs", "show", "--format=", "--first-parent", "--no-ext-diff", "--no-textconv", "--unified=20", commit.id]
        if let path { args += ["--", path] }
        return try await run(args)
    }

    public func switchBranch(_ name: String) async throws { _ = try await run(["switch", "--", name]) }

    public func bringChanges(to branch: String) async throws -> String? {
        guard !(try await load().files).isEmpty else { try await switchBranch(branch); return nil }
        _ = try await run(["stash", "push", "--include-untracked", "-m", "Silver: bring changes to \(branch)"])
        let stash = try await run(["rev-parse", "refs/stash"]).trimmingCharacters(in: .whitespacesAndNewlines)
        do { try await switchBranch(branch) }
        catch {
            let switchError = error.localizedDescription
            do { _ = try await run(["stash", "apply", "--index", stash]) }
            catch { throw GitFailure("The branch could not be switched. Your work is preserved in stash \(stash). \(switchError)\n\(error.localizedDescription)") }
            try await dropStash(stash)
            throw GitFailure(switchError)
        }
        do {
            _ = try await run(["stash", "apply", "--index", stash])
        } catch {
            let status = try await load()
            if status.files.isEmpty {
                do { _ = try await run(["stash", "apply", stash]) }
                catch { return "Switched to \(branch). Some changes need resolving. Your original work is preserved in stash \(stash).\n\n\(error.localizedDescription)" }
            } else {
                return "Switched to \(branch). Some changes need resolving. Your original work is preserved in stash \(stash).\n\n\(error.localizedDescription)"
            }
        }
        try await dropStash(stash)
        return nil
    }

    func dropStash(_ hash: String) async throws {
        let list = try await run(["stash", "list", "--format=%H%x09%gd"])
        if let entry = list.split(separator: "\n").first(where: { $0.hasPrefix(hash + "\t") }), let ref = entry.split(separator: "\t").last {
            _ = try await run(["stash", "drop", String(ref)])
        }
    }

    /// Unstaged discard restores the index version. All-changes discard restores HEAD.
    /// New files go to the system Trash instead of being permanently deleted.
    @discardableResult
    public func discard(_ file: GitFile, includingStaged: Bool) async throws -> URL? {
        let fileURL = url.appendingPathComponent(file.path)
        var trashedURL: NSURL?
        if file.isUntracked {
            try FileManager.default.trashItem(at: fileURL, resultingItemURL: &trashedURL)
            return trashedURL as URL?
        }
        if !includingStaged && !file.isConflicted {
            _ = try await run(["--literal-pathspecs", "restore", "--worktree", "--", file.path])
            return nil
        }
        let hasHead = (try? await run(["rev-parse", "--verify", "HEAD"])) != nil
        var paths = [file.path]
        if let original = file.originalPath { paths.append(original) }
        let trackedInHead = hasHead ? try await run(["--literal-pathspecs", "ls-tree", "-z", "--name-only", "HEAD", "--"] + paths) : ""
        if !trackedInHead.isEmpty {
            _ = try await run(["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree", "--"] + paths)
        } else {
            if FileManager.default.fileExists(atPath: fileURL.path) || (try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                try FileManager.default.trashItem(at: fileURL, resultingItemURL: &trashedURL)
            }
            _ = try await run(["--literal-pathspecs", "rm", "--cached", "--force", "--"] + paths)
        }
        return trashedURL as URL?
    }
    public func createBranch(_ name: String) async throws {
        guard !name.isEmpty, !name.hasPrefix("-") else { throw GitFailure("Enter a valid branch name.") }
        _ = try await run(["check-ref-format", "--branch", name])
        _ = try await run(["switch", "-c", name])
    }
    public func fetch() async throws { _ = try await run(["fetch", "--all", "--prune"]) }

    /// Fast-forwards when possible, otherwise merges without rewriting local commits.
    public func pull() async throws {
        let target = try await trackingTarget()
        try await integrate(remote: target.remote, ref: target.ref)
    }

    /// Keeps Git's configured push destination, integrating a rejected current branch once.
    public func push(progress: (@Sendable (GitTransferProgress) async -> Void)? = nil) async throws {
        try await push(arguments: ["push", "--porcelain", "--progress"], progress: progress)
    }

    private func trackingTarget() async throws -> (remote: String, ref: String) {
        let branch = try await run(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let remote = try? await run(["config", "--get", "branch.\(branch).remote"]).trimmingCharacters(in: .whitespacesAndNewlines),
              let ref = try? await run(["config", "--get", "branch.\(branch).merge"]).trimmingCharacters(in: .whitespacesAndNewlines),
              !remote.isEmpty, ref.hasPrefix("refs/heads/") else {
            throw GitFailure("This branch doesn’t have an upstream yet. Publish it before pulling or pushing.")
        }
        return (remote, ref)
    }

    private func push(arguments: [String], progress: (@Sendable (GitTransferProgress) async -> Void)?) async throws {
        let output: (@Sendable (String) async -> Void)?
        if let progress {
            output = { line in
                if let sample = GitTransferProgress.parse(line) { await progress(sample) }
            }
        } else { output = nil }
        let branch = try await run(["symbolic-ref", "--quiet", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        var integrated = false
        var migrated = false
        var pushArguments = arguments
        while true {
            if let progress { await progress(GitTransferProgress()) }
            // Upload explicitly so existing or disabled pre-push hooks can be left intact.
            if (try? await run(["config", "--get", "filter.lfs.process"])) != nil {
                let preview: String
                do { preview = try await run(["push", "--dry-run"] + pushArguments.dropFirst()) }
                catch let failure as GitFailure { preview = failure.standardOutput }
                if let target = GitPushTarget(output: preview, branch: branch), !target.rejected {
                    _ = try await GitRunner.run(["lfs", "push", try await lfsRemote(for: target.remote), branch], at: url, progress: output)
                }
            }
            do { _ = try await GitRunner.run(pushArguments, at: url, progress: output); return }
            catch let failure as GitFailure {
                guard let target = GitPushTarget(output: failure.standardOutput, branch: branch), target.rejected else { throw failure }
                if target.stale && !integrated {
                    integrated = true
                    if let progress { await progress(GitTransferProgress(phase: "Merging incoming changes…")) }
                    try await integrate(remote: target.remote, ref: target.ref)
                } else if GitLargeFileRecovery.isRejection(failure.message) && !migrated {
                    migrated = true
                    if let progress { await progress(GitTransferProgress(phase: "Preparing large files…")) }
                    try await GitLargeFileRecovery(repository: self).migrate(branch: branch, remote: target.remote)
                    // Retry just the repaired branch, never a mirror containing backup refs.
                    let publish = arguments.contains("--set-upstream") ? ["--set-upstream"] : []
                    let remote = try await lfsRemote(for: target.remote)
                    pushArguments = ["push", "--porcelain", "--progress"] + publish + ["--", remote, "HEAD:" + target.ref]
                } else { throw failure }
                // Each recovery is attempted once, including when both failures occur together.
            }
        }
    }

    private func lfsRemote(for address: String) async throws -> String {
        let names = try await run(["remote"]).split(separator: "\n")
        for name in names {
            let addresses = try await run(["remote", "get-url", "--push", "--all", String(name)]).split(separator: "\n")
            if addresses.contains(Substring(address)) { return String(name) }
        }
        return address
    }

    func gitStateExists(_ name: String) async throws -> Bool {
        let path = try await run(["rev-parse", "--git-path", name]).trimmingCharacters(in: .whitespacesAndNewlines)
        let stateURL = path.hasPrefix("/") ? URL(fileURLWithPath: path) : url.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: stateURL.path)
    }

    func requireFinishedOperation() async throws {
        for state in ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "sequencer"] {
            guard try await !gitStateExists(state) else {
                throw GitFailure("Finish or cancel the current Git operation before syncing this branch.")
            }
        }
    }

    private func integrate(remote: String, ref: String) async throws {
        try await requireFinishedOperation()
        _ = try await run(["fetch", "--no-tags", "--", remote, ref])
        let incoming = try await run(["rev-parse", "FETCH_HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let counts = try await run(["rev-list", "--left-right", "--count", "HEAD..." + incoming]).split(whereSeparator: { $0.isWhitespace })
        guard counts.last != "0" else { return }

        let status = try await run(["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        guard !GitParser.status(status).contains(where: \.isConflicted) else {
            throw GitFailure("Resolve the conflicting files before syncing this branch.")
        }
        let stash = try await preserveSyncWork()

        do {
            _ = try await run(["merge", "--ff", "--no-edit", "--no-autostash", "--no-squash", "--commit", incoming])
        } catch {
            let mergeError = error
            let conflicts = (try? await run(["diff", "--name-only", "--diff-filter=U", "-z"]))?.split(separator: "\0").map(String.init) ?? []
            if try await gitStateExists("MERGE_HEAD") {
                do { _ = try await run(["merge", "--abort"]) }
                catch {
                    throw GitFailure("The update couldn’t be cancelled. Finish or cancel the merge before syncing again."
                        + (stash.map { " Your uncommitted work is preserved in stash \($0)." } ?? "") + "\n\n" + error.localizedDescription)
                }
            }
            try await restoreSyncWork(stash)
            if !conflicts.isEmpty {
                throw GitFailure("Local and remote changes conflict in:\n\n" + conflicts.joined(separator: "\n")
                    + "\n\nThe update was cancelled and your work was restored. Merge these changes manually, then push again.")
            }
            throw mergeError
        }
        try await restoreSyncWork(stash)
    }

    func preserveSyncWork() async throws -> String? {
        if try await !run(["status", "--porcelain=v1", "-z", "--untracked-files=all"]).isEmpty {
            let previousStashes = try await run(["stash", "list", "--format=%H"])
            _ = try await run(["stash", "push", "--include-untracked", "-m", "Silver: preserve work while syncing"])
            let stashes = try await run(["stash", "list", "--format=%H"])
            // Dirty submodules can make stash a no-op. Never restore or drop an older entry.
            if stashes != previousStashes { return stashes.split(separator: "\n").first.map(String.init) }
        }
        return nil
    }

    func restoreSyncWork(_ stash: String?) async throws {
        guard let stash else { return }
        do { _ = try await run(["stash", "apply", "--index", stash]) }
        catch {
            throw GitFailure("Your uncommitted changes couldn’t be fully restored after syncing. Your original work is preserved in stash \(stash). Resolve or restore it before syncing again.\n\n" + error.localizedDescription)
        }
        try await dropStash(stash)
    }

    /// The branch HEAD tracks on a remote, or nil when it has none (or HEAD is detached).
    public func upstream() async -> String? {
        let name = try? await run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}"]).trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    /// The remote a new branch is published to: origin when it exists, otherwise the only remote.
    public func publishRemote() async throws -> String {
        let remotes = try await run(["remote"]).split(separator: "\n").map(String.init)
        if remotes.contains("origin") { return "origin" }
        guard let remote = remotes.first else { throw GitFailure("This repository doesn’t have a remote yet. Add one with git remote add, then push again.") }
        return remote
    }

    /// Pushes the current branch to a remote for the first time and makes it the upstream.
    public func publish(progress: (@Sendable (GitTransferProgress) async -> Void)? = nil) async throws {
        guard let branch = try? await run(["symbolic-ref", "--quiet", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty else {
            throw GitFailure("Switch to a branch before pushing.")
        }
        let remote = try await publishRemote()
        try await push(arguments: ["push", "--porcelain", "--progress", "--set-upstream", "--", remote, "HEAD:refs/heads/" + branch], progress: progress)
    }

    public static func clone(remote: String, to destination: URL) async throws {
        guard !remote.hasPrefix("-"), !remote.isEmpty else { throw GitFailure("Enter a repository URL.") }
        _ = try await GitRunner.run(["clone", "--", remote, destination.path])
    }

    public static func initialize(at url: URL) async throws {
        _ = try await GitRunner.run(["init", "-b", "main", "--", url.path])
    }
}
