import SwiftUI

enum RepositorySheet: String, Identifiable {
    case renameBranch, merge, squashMerge, rebase, compare, newWorktree, settings, pullRequest
    var id: String { rawValue }
}

/// Actions behind the Repository and Branch menus.
extension RepositoryStore {
    var root: URL { snapshot?.root ?? git.url }
    var currentBranch: GitBranch? { snapshot?.branches.first(where: \.current) }
    var defaultBranch: GitDefaultBranch? { snapshot?.defaultBranch }
    var isOnDefaultBranch: Bool { currentBranch != nil && currentBranch?.name == defaultBranch?.name }
    /// The GitHub repository behind the primary remote, if there is one.
    var gitHub: HostedRepository? { snapshot?.hosted.flatMap { $0.isGitHub ? $0 : nil } }
    var operation: GitOperation? { snapshot?.operation }
    var isReady: Bool { snapshot != nil && !isBusy && !isGenerating }
    /// Local and remote history have both moved on, which is what a rebase of a published branch leaves.
    var hasDiverged: Bool { (snapshot?.ahead ?? 0) > 0 && (snapshot?.behind ?? 0) > 0 }
    /// The current branch's name on its remote, which can differ from the local name.
    var remoteBranchName: String? {
        guard let upstream = currentBranch?.upstream, let slash = upstream.firstIndex(of: "/") else { return nil }
        return String(upstream[upstream.index(after: slash)...])
    }
    /// Branches other than the current one, local first, for merge, rebase and compare pickers.
    var otherBranches: [GitBranch] {
        // A remote's HEAD is listed by its bare remote name (or remote/HEAD); it isn't a branch to pick.
        let candidates = (snapshot?.branches ?? []).filter { !$0.current && !($0.remote && (!$0.name.contains("/") || $0.name.hasSuffix("/HEAD"))) }
        return candidates.filter { !$0.remote } + candidates.filter(\.remote)
    }

    // MARK: Syncing

    func fetch() async {
        await perform("Fetching…") { try await self.git.fetch(); try await self.reload() }
    }

    func forcePush() async {
        await perform("Force pushing…") {
            self.pushProgress = GitTransferProgress()
            defer { self.pushProgress = nil }
            do {
                try await self.git.forcePush { sample in await MainActor.run { self.pushProgress = sample } }
            } catch { try? await self.reload(); throw error }
            try await self.reload()
        }
    }

    // MARK: Branches

    func renameCurrentBranch(to name: String) async throws {
        guard let branch = currentBranch else { throw GitFailure("Switch to a branch before renaming it.") }
        try await git.renameBranch(branch.name, to: name)
        try await reload()
    }

    func deleteBranch(_ name: String, deleteRemote: Bool) async {
        await perform("Deleting branch…") {
            do { try await self.git.deleteBranch(name, switchingTo: self.defaultBranch?.name, deleteRemote: deleteRemote) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
        }
    }

    func stashAll() async {
        guard let branch = currentBranch?.name else { return }
        await perform("Stashing…") {
            try await self.git.stashAll(branch: branch)
            try await self.reload()
        }
    }

    func restoreStash() async {
        guard let stash = snapshot?.stash else { return }
        await perform("Restoring…") {
            do { try await self.git.restoreStash(stash) }
            catch { try? await self.reload(); throw error }
            try await self.reload()
        }
    }

    func discardStash(_ stash: GitStashEntry) async {
        await perform("Discarding stash…") {
            try await self.git.discardStash(stash)
            try await self.reload()
        }
    }

    /// How many of the newest commits can be stashed: ones that aren't pushed, newer than any merge
    /// and not the repository's first commit. None while commits are already stashed on this branch.
    var stashableCommitCount: Int {
        guard let snapshot, let branch = currentBranch, snapshot.stashedCommits == nil else { return 0 }
        let commits = snapshot.commits
        var limit = branch.upstream.isEmpty ? commits.count : snapshot.ahead
        if let merge = commits.firstIndex(where: { $0.parents.count > 1 }) { limit = min(limit, merge) }
        if let first = commits.firstIndex(where: \.parents.isEmpty) { limit = min(limit, first) }
        return min(limit, commits.count)
    }

    /// Takes `commit` and every newer one off the current branch until they're restored.
    func stashCommits(through commit: GitCommit) async {
        guard let branch = currentBranch?.name else { return }
        await perform("Stashing commits…") {
            do { try await self.git.stashCommits(through: commit.id, branch: branch) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
        }
    }

    func restoreStashedCommits() async {
        guard let stashed = snapshot?.stashedCommits else { return }
        await perform("Restoring commits…") {
            let outcome: GitMergeOutcome
            do { outcome = try await self.git.restoreStashedCommits(stashed) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
            if case .conflicts = outcome { self.report(outcome, ref: "") }
        }
    }

    func discardStashedCommits(_ stashed: GitStashedCommits) async {
        await perform("Discarding stashed commits…") {
            try await self.git.discardStashedCommits(stashed)
            try await self.reload()
        }
    }

    // MARK: Merging

    func merge(_ ref: String, squash: Bool) async {
        await perform(squash ? "Squashing…" : "Merging…") {
            let outcome: GitMergeOutcome
            do { outcome = try await self.git.merge(ref, squash: squash) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
            if squash, case .conflicts = outcome, self.summary.isEmpty { self.summary = "Squash \(ref) into \(self.currentBranch?.name ?? "branch")" }
            self.report(outcome, ref: ref)
        }
    }

    /// Merges the latest default branch from its remote, like GitHub Desktop's Update from main.
    func updateFromDefaultBranch() async {
        guard let target = defaultBranch else { return }
        await perform("Updating…") {
            if let remoteRef = target.remoteRef, let slash = remoteRef.firstIndex(of: "/") {
                _ = try await self.git.run(["fetch", "--no-tags", String(remoteRef[..<slash]), target.name])
            }
            let outcome: GitMergeOutcome
            do { outcome = try await self.git.merge(target.mergeRef) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
            self.report(outcome, ref: target.mergeRef)
        }
    }

    func rebase(onto ref: String) async {
        await perform("Rebasing…") {
            let outcome: GitMergeOutcome
            do { outcome = try await self.git.rebase(onto: ref) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
            self.report(outcome, ref: ref)
            if outcome == .merged, self.hasDiverged {
                self.noticeTitle = "Branch Rebased"
                self.notice = "\(self.currentBranch?.name ?? "This branch") is now based on \(ref). The remote still has the old commits, so use Repository › Force Push… to replace them."
            }
        }
    }

    func abortOperation(_ operation: GitOperation) async {
        await perform("Aborting…") {
            do { try await self.git.abortOperation(operation) }
            catch { try? await self.reload(); throw error }
            try await self.reload()
        }
    }

    func continueOperation() async {
        guard let operation else { return }
        await perform("Continuing…") {
            let outcome: GitMergeOutcome
            do { outcome = try await self.git.continueOperation(operation) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
            if case .conflicts = outcome { self.report(outcome, ref: "") }
        }
    }

    func resolveConflict(_ file: GitFile, keepingCurrent: Bool) async {
        // During a rebase the commit being replayed is "theirs" and the new base is "ours".
        let choice: GitConflictChoice = (operation == .rebase) != keepingCurrent ? .ours : .theirs
        await perform("Resolving…") {
            try await self.git.resolveConflict(file.path, using: choice)
            try await self.reload()
        }
    }

    func markResolved(_ file: GitFile) async {
        await perform("Resolving…") {
            try await self.git.markResolved(file.path)
            try await self.reload()
        }
    }

    private func report(_ outcome: GitMergeOutcome, ref: String) {
        switch outcome {
        case .merged: break
        case .upToDate:
            noticeTitle = "Already Up to Date"
            notice = "\(currentBranch?.name ?? "This branch") already contains every commit from \(ref)."
        case .conflicts(let paths):
            section = .changes
            var list = paths.prefix(8).joined(separator: "\n")
            if paths.count > 8 { list += "\nand \(paths.count - 8) more" }
            noticeTitle = "Resolve Conflicts"
            notice = "These files changed on both sides:\n\n\(list)\n\nEdit each one, or right-click it to keep one side, then choose \(operation?.continueTitle ?? "Continue")."
        }
    }

    // MARK: Comparing

    func compare(with ref: String) async {
        await perform("Comparing…") {
            let comparison = try await self.git.compare(with: ref)
            self.comparison = comparison
            self.comparisonShowsAhead = comparison.behind.isEmpty && !comparison.ahead.isEmpty
            self.selectedCommitID = self.commits.first?.id
            self.section = .history
        }
    }

    func endComparison() {
        comparison = nil
        selectedCommitID = snapshot?.commits.first?.id
    }

    // MARK: GitHub

    func openOnGitHub(_ url: (HostedRepository) -> URL) {
        guard let gitHub else { error = "This repository’s remote isn’t on GitHub."; return }
        NSWorkspace.shared.open(url(gitHub))
    }

    func createPullRequest(base chosenBase: String? = nil) {
        guard let gitHub, currentBranch != nil else { return }
        guard let head = remoteBranchName else {
            Task {
                do {
                    pendingPublish = try await git.publishRemote()
                    pullRequestBase = chosenBase
                    createPullRequestAfterPublish = true
                } catch { self.error = error.localizedDescription }
            }
            return
        }
        let base = chosenBase ?? defaultBranch?.name ?? "main"
        guard head != base else { error = "Switch to the branch you want to propose before creating a pull request."; return }
        NSWorkspace.shared.open(gitHub.pullRequestURL(base: base, head: head))
    }

    // MARK: Other apps

    func showInFinder() { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: root.path) }

    func openInTerminal() {
        guard let terminal = ExternalApps.terminal else { error = "No terminal app was found."; return }
        launch { try await ExternalApps.open(self.root, with: terminal) }
    }

    func openInEditor() {
        guard let editor = ExternalApps.editor else { error = "No supported editor was found. Use Open With… to choose any app."; return }
        launch { try await ExternalApps.open(self.root, with: editor) }
    }

    func openInAgent() {
        guard let terminal = ExternalApps.terminal else { error = "No terminal app was found."; return }
        let agent = ExternalApps.agent
        launch { try await ExternalApps.run(agent.command, in: self.root, terminal: terminal) }
    }

    func openWith() {
        guard let app = ExternalApps.chooseApplication() else { return }
        launch { try await ExternalApps.open(self.root, withApplicationAt: app) }
    }

    private func launch(_ work: @escaping @MainActor () async throws -> Void) {
        Task { do { try await work() } catch { self.error = error.localizedDescription } }
    }
}
