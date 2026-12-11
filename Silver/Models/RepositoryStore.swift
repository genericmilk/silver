import SwiftUI

enum RepositorySection: String, CaseIterable, Identifiable {
    case changes = "Changes", history = "History", branches = "Branches"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .changes: "square.and.pencil"; case .history: "clock"; case .branches: "arrow.triangle.branch" }
    }
}

@MainActor @Observable
final class RepositoryStore {
    let git: GitRepository
    var snapshot: RepositorySnapshot?
    var sidebarVisible = true
    var showProjectSwitcher = false
    var section: RepositorySection = .changes
    var isBusy = false
    var error: String?
    var activity = ""
    /// The step of `activity` that is running right now, such as which part of a refresh.
    var activityDetail: String?
    var pushProgress: GitTransferProgress?
    /// Set while an operation that can be cancelled is running.
    private(set) var interruption: GitInterruption?
    private(set) var isCancelling = false
    var selectedCommitID: String?
    var selectedFileID: String?
    var summary = "" { didSet { saveDraft() } }
    var commitBody = "" { didSet { saveDraft() } }
    var search = ""
    var isGenerating = false
    var showNewBranch = false
    var hasLoaded = false
    var revision = 0
    var pendingDiscard: DiscardRequest?
    var selection = ChangeSelection()
    var pendingBranch: GitBranch?
    var notice: String?
    /// Counts successful commits so views can celebrate each one.
    var commitsMade = 0
    /// Whether the most recent commit also reached the remote.
    var lastCommitPushed = false
    /// Selected files went missing before a commit, and the user picks how to carry on.
    var pendingRecovery: CommitRecovery?
    /// The branch has no upstream and the user is asked whether to publish it to this remote.
    var pendingPublish: String?
    /// Open the pull request page once the pending publish finishes.
    var createPullRequestAfterPublish = false
    var pullRequestBase: String?
    /// Title for `notice` when it isn't about changes that need attention.
    var noticeTitle: String?
    /// The sheet a menu command opened.
    var sheet: RepositorySheet?
    var pendingBranchDeletion: String?
    var pendingForcePush = false
    var pendingAbort: GitOperation?
    var pendingStashDiscard: GitStashEntry?
    var pendingStashedCommitsDiscard: GitStashedCommits?
    /// History shows these commits instead of the branch's own while comparing to another branch.
    var comparison: GitComparison?
    var comparisonShowsAhead = false

    init(url: URL) {
        git = GitRepository(url: url)
        let draft = UserDefaults.standard.dictionary(forKey: "commitDraft-" + url.path) as? [String: String]
        summary = draft?["summary"] ?? ""
        commitBody = draft?["body"] ?? ""
    }
    private func saveDraft() {
        UserDefaults.standard.set(["summary": summary, "body": commitBody], forKey: "commitDraft-" + git.url.path)
    }
    var files: [GitFile] { snapshot?.files ?? [] }
    var staged: [GitFile] { files.filter(\.isStaged) }
    var unstaged: [GitFile] { files.filter(\.hasUnstagedChanges) }
    var selectedFile: GitFile? { files.first { $0.id == selectedFileID } }
    var checkedFiles: [GitFile] { files.filter { selection.checked.contains($0.path) } }
    var selectedCommit: GitCommit? {
        ((snapshot?.commits ?? []) + (comparison?.ahead ?? []) + (comparison?.behind ?? [])).first { $0.id == selectedCommitID }
    }
    var commits: [GitCommit] {
        let source = comparison.map { comparisonShowsAhead ? $0.ahead : $0.behind } ?? snapshot?.commits ?? []
        return source.filter { search.isEmpty || "\($0.subject) \($0.author) \($0.id) \($0.body)".localizedCaseInsensitiveContains(search) }
    }

    func reload() async throws {
        let previousBranch = snapshot?.branch
        defer { activityDetail = nil }
        snapshot = try await git.load { detail in await MainActor.run { self.activityDetail = detail } }
        if previousBranch != nil, previousBranch != snapshot?.branch { comparison = nil }
        revision += 1
        selection.reconcile(paths: files.map(\.path))
        hasLoaded = true
        if selectedFileID == nil || !files.contains(where: { $0.id == selectedFileID }) { selectedFileID = files.first?.id }
        if selectedCommitID == nil { selectedCommitID = snapshot?.commits.first?.id }
    }

    func refresh() async {
        guard !isBusy else { return }
        await perform("Refreshing…") { try await self.reload() }
    }

    func perform(_ label: String, operation: () async throws -> Void) async {
        guard !isBusy else { return }
        isBusy = true
        activity = label
        let interruption = GitInterruption()
        self.interruption = interruption
        defer { isBusy = false; activity = ""; activityDetail = nil; self.interruption = nil; isCancelling = false }
        do { try await GitInterruption.$current.withValue(interruption) { try await operation() } }
        catch is GitInterrupted {
            // Cancelling isn't a failure. Refresh, since the operation may have got partway.
            try? await reload()
        }
        catch { self.error = error.localizedDescription }
    }

    /// Stops the running operation at the Git command it's waiting on.
    func cancelOperation() {
        guard let interruption, !isCancelling else { return }
        isCancelling = true
        interruption.interrupt()
    }

    func stage(_ file: GitFile) async {
        await perform("Staging…") { try await self.git.stage(file); try await self.reload() }
    }
    func unstage(_ file: GitFile) async {
        await perform("Unstaging…") { try await self.git.unstage(file); try await self.reload() }
    }
    func stageAll() async {
        await perform("Staging…") { _ = try await self.git.run(["add", "--all"]); try await self.reload() }
    }
    func unstageAll() async {
        await perform("Unstaging…") {
            try await self.git.unstage(self.staged)
            try await self.reload()
        }
    }
    /// Commits the checked files. Files that vanished since the last refresh are caught first,
    /// so the user can choose how to handle them instead of the commit failing.
    func commit(push: Bool = false, publish: Bool = true) async {
        guard !checkedFiles.isEmpty, !isBusy else { return }
        let options = CommitRecovery.Options(push: push, publish: publish)
        let vanished = (try? await git.vanishedFiles(checkedFiles)) ?? []
        if !vanished.isEmpty {
            pendingRecovery = CommitRecovery(files: vanished, others: checkedFiles.count - vanished.count, options: options)
            return
        }
        await performCommit(options)
    }

    private func performCommit(_ options: CommitRecovery.Options) async {
        guard !checkedFiles.isEmpty else { return }
        await perform(options.push ? "Committing & pushing…" : "Committing…") {
            let files = self.checkedFiles
            do { try await self.git.commit(files: files, summary: self.summary, body: self.commitBody) }
            catch {
                try? await self.reload()
                if let file = await self.git.vanishedFile(from: error) {
                    self.pendingRecovery = CommitRecovery(files: [file], others: files.count(where: { $0.path != file.path }), options: options)
                    return
                }
                throw error
            }
            self.summary = ""
            self.commitBody = ""
            self.lastCommitPushed = false
            self.commitsMade += 1
            try await self.reload()
            guard options.push else { return }
            self.activity = "Pushing…"
            do {
                if try await self.pushBranch(publish: options.publish) { self.lastCommitPushed = true }
            } catch {
                try? await self.reload()
                throw GitFailure("Your commit was saved, but it couldn’t be pushed.\n\n" + error.localizedDescription)
            }
            try await self.reload()
        }
    }

    func resolve(_ recovery: CommitRecovery, with method: CommitRecovery.Method) async {
        pendingRecovery = nil
        switch method {
        case .skip:
            for file in recovery.files { selection.set(file.path, checked: false) }
            await performCommit(recovery.options)
        case .commitDeletion:
            // Tracked files are staged as deletions; new files that vanished have nothing to commit.
            for file in recovery.files where !file.trackedInHead { selection.set(file.path, checked: false) }
            await performCommit(recovery.options)
        case .restore:
            await perform("Restoring…") {
                try await self.git.restoreFromHead(recovery.tracked)
                try await self.reload()
            }
        case .refresh:
            await refresh()
        }
    }

    func push(publish: Bool) async {
        await perform("Pushing…") {
            do { _ = try await self.pushBranch(publish: publish) }
            catch { try? await self.reload(); throw error }
            try await self.reload()
        }
    }

    func pull() async {
        await perform("Pulling…") {
            do { try await self.git.pull() }
            catch { try? await self.reload(); throw error }
            try await self.reload()
        }
    }

    func publishBranch() async {
        let openPullRequest = createPullRequestAfterPublish
        createPullRequestAfterPublish = false
        await perform("Pushing…") {
            do { try await self.transfer(publishing: true) }
            catch { try? await self.reload(); throw error }
            try await self.reload()
            if openPullRequest { self.createPullRequest(base: self.pullRequestBase) }
        }
    }

    /// Pushes, publishing a branch that has no upstream yet. Returns false when it asks the user first.
    func pushBranch(publish: Bool) async throws -> Bool {
        guard await git.upstream() == nil else { try await transfer(publishing: false); return true }
        if publish { try await transfer(publishing: true); return true }
        pendingPublish = try await git.publishRemote()
        return false
    }
    func transfer(publishing: Bool) async throws {
        pushProgress = GitTransferProgress()
        defer { pushProgress = nil }
        let progress: @Sendable (GitTransferProgress) async -> Void = { sample in
            await MainActor.run { self.pushProgress = sample }
        }
        if publishing { try await git.publish(progress: progress) }
        else { try await git.push(progress: progress) }
    }

    func discard(_ request: DiscardRequest) async {
        await perform("Discarding changes…") {
            for file in request.files { try await self.git.discard(file, includingStaged: request.includingStaged) }
            try await self.reload()
        }
    }
    func switchBranch(_ branch: GitBranch) async {
        guard !isGenerating, !branch.remote, !branch.current else { return }
        await perform("Switching branch…") {
            do { try await self.git.switchBranch(branch.name) }
            catch {
                if !self.files.isEmpty && (error.localizedDescription.contains("would be overwritten") || error.localizedDescription.contains("Please commit") || error.localizedDescription.contains("Please move or remove")) {
                    self.pendingBranch = branch
                    return
                }
                throw error
            }
            self.selectedCommitID = nil
            try await self.reload()
        }
    }
    func bringChanges(to branch: GitBranch) async {
        await perform("Bringing changes…") {
            do { self.notice = try await self.git.bringChanges(to: branch.name) }
            catch { try? await self.reload(); throw error }
            self.selectedCommitID = nil
            try await self.reload()
        }
    }
    func generate(using preferences: Preferences) async {
        guard !isGenerating, !isBusy else { return }
        isGenerating = true
        defer { isGenerating = false }
        do {
            let diff = try await git.selectedDiff(files: checkedFiles)
            guard !diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw GitFailure("Choose changes before writing a commit message.") }
            let result = try await CommitWriter.generate(diff: diff, provider: preferences.provider, model: preferences.model, instruction: preferences.instruction)
            summary = result.summary
            commitBody = result.body
        } catch { self.error = error.localizedDescription }
    }
}

struct DiscardRequest {
    let files: [GitFile]
    let includingStaged: Bool
    var title: String { files.count == 1 ? "Discard changes to \((files[0].path as NSString).lastPathComponent)?" : "Discard all changes?" }
    var message: String {
        (includingStaged ? "Staged and unstaged changes will be discarded." : "Unstaged changes will be discarded. Staged changes will be kept.") + " New files will be moved to Trash. Changes to tracked files cannot be undone."
    }
}

struct CommitRecovery {
    struct Options {
        let push: Bool
        let publish: Bool
    }
    enum Method { case skip, commitDeletion, restore, refresh }

    let files: [VanishedFile]
    /// How many other checked files could still be committed without the missing ones.
    let others: Int
    let options: Options
    var tracked: [String] { files.filter(\.trackedInHead).map(\.path) }
    private var action: String { options.push ? "Commit & Push" : "Commit" }

    var title: String {
        files.count == 1 ? "“\((files[0].path as NSString).lastPathComponent)” is no longer on disk" : "\(files.count) selected files are no longer on disk"
    }
    var message: String {
        var lines = files.prefix(5).map(\.path)
        if files.count > 5 { lines.append("and \(files.count - 5) more") }
        var text = lines.joined(separator: "\n") + "\n\n"
        text += files.count == 1 ? "It was deleted, moved or renamed after Silver last refreshed." : "They were deleted, moved or renamed after Silver last refreshed."
        if !tracked.isEmpty { text += " Files from the last commit can be committed as deleted or restored." }
        if tracked.count < files.count, !tracked.isEmpty { text += " New files that are missing are left out." }
        return text
    }
    var skipTitle: String { "\(action) Without \(files.count == 1 ? "It" : "Them")" }
    var deletionTitle: String { "\(action) as Deleted" }
    var restoreTitle: String { "Restore from Last Commit" }
}
