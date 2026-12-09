import SwiftUI

/// Shared chrome for the small sheets the Repository and Branch menus open.
private struct SheetForm<Content: View>: View {
    let title: String
    var message: String? = nil
    var width: CGFloat = 460
    let action: String
    var destructive = false
    let canSubmit: Bool
    let busy: Bool
    let error: String?
    let submit: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title2.bold())
            if let message { Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            content()
            if let error { Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(action, role: destructive ? .destructive : nil, action: submit)
                    .keyboardShortcut(.defaultAction).disabled(!canSubmit || busy)
            }
        }.padding(24).frame(width: width).disabled(busy).interactiveDismissDisabled(busy)
    }
}

struct RenameBranchView: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        let current = store.currentBranch?.name ?? ""
        SheetForm(title: "Rename Branch",
                  message: store.currentBranch?.upstream.isEmpty == false ? "Only the local branch is renamed. It keeps tracking \(store.currentBranch?.upstream ?? "its remote branch")." : nil,
                  action: "Rename", canSubmit: !name.trimmingCharacters(in: .whitespaces).isEmpty && name != current, busy: busy, error: error) {
            Task {
                busy = true
                do { try await store.renameCurrentBranch(to: name); dismiss() }
                catch { self.error = error.localizedDescription }
                busy = false
            }
        } content: {
            TextField("Branch name", text: $name).textFieldStyle(.roundedBorder)
        }
        .onAppear { name = current }
    }
}

/// Picks another branch for merging, squashing, rebasing or comparing.
struct BranchPickerSheet: View {
    enum Purpose { case merge, squash, rebase, compare }
    let store: RepositoryStore
    let purpose: Purpose
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selection: String?
    @State private var incoming: Int?
    @State private var outgoing: Int?

    private var current: String { store.currentBranch?.name ?? store.snapshot?.branch ?? "this branch" }
    private var branches: [GitBranch] {
        store.otherBranches.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }
    private var title: String {
        switch purpose {
        case .merge: "Merge into \(current)"
        case .squash: "Squash and Merge into \(current)"
        case .rebase: "Rebase \(current)"
        case .compare: "Compare to Branch"
        }
    }
    private var action: String {
        switch purpose {
        case .merge: "Merge"
        case .squash: "Squash and Merge"
        case .rebase: "Rebase"
        case .compare: "Compare"
        }
    }
    private var summary: String? {
        guard let selection, let incoming else { return nil }
        let commits = { (count: Int) in count == 1 ? "1 commit" : "\(count) commits" }
        switch purpose {
        case .merge: return incoming == 0 ? "\(current) is already up to date with \(selection)." : "This merges \(commits(incoming)) from \(selection) into \(current)."
        case .squash: return incoming == 0 ? "\(current) is already up to date with \(selection)." : "The \(commits(incoming)) from \(selection) become a single commit on \(current)."
        case .rebase:
            if incoming == 0 { return "\(current) is already based on the latest \(selection)." }
            return "\(commits(outgoing ?? 0)) on \(current) will be replayed on top of \(commits(incoming)) from \(selection)." + (store.currentBranch?.upstream.isEmpty == false ? " A published branch then needs a force push." : "")
        case .compare: return "\(current) is \(outgoing ?? 0) ahead of and \(incoming) behind \(selection)."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold())
            TextField("Filter branches", text: $search).textFieldStyle(.roundedBorder)
            List(selection: $selection) {
                ForEach(branches) { branch in
                    Label(branch.name, systemImage: branch.remote ? "network" : "arrow.triangle.branch").tag(branch.name)
                }
            }
            .listStyle(.bordered).frame(height: 260)
            .overlay { if branches.isEmpty { Text("No other branches").foregroundStyle(.secondary) } }
            Text(summary ?? (purpose == .rebase && store.files.isEmpty == false ? "Commit or stash your changes before rebasing." : " "))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button(action) { submit() }.keyboardShortcut(.defaultAction)
                    .disabled(selection == nil || (purpose != .compare && incoming == 0) || (purpose == .rebase && !store.files.isEmpty))
            }
        }
        .padding(24).frame(width: 480)
        .onAppear { selection = store.defaultBranch.flatMap { target in store.otherBranches.contains { $0.name == target.mergeRef } ? target.mergeRef : nil } }
        .task(id: selection) {
            incoming = nil
            outgoing = nil
            guard let selection else { return }
            incoming = await store.git.commitCount(from: "HEAD", to: selection)
            outgoing = await store.git.commitCount(from: selection, to: "HEAD")
        }
    }

    private func submit() {
        guard let selection else { return }
        dismiss()
        Task {
            switch purpose {
            case .merge: await store.merge(selection, squash: false)
            case .squash: await store.merge(selection, squash: true)
            case .rebase: await store.rebase(onto: selection)
            case .compare: await store.compare(with: selection)
            }
        }
    }
}

struct NewWorktreeView: View {
    let store: RepositoryStore
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var createBranch = true
    @State private var name = ""
    @State private var existing: String?
    @State private var base: String?
    @State private var destination: URL?
    @State private var error: String?
    @State private var busy = false

    private var branch: String { createBranch ? name.trimmingCharacters(in: .whitespacesAndNewlines) : existing ?? "" }
    private var suggestedDestination: URL? {
        guard !branch.isEmpty else { return nil }
        let folder = store.root.lastPathComponent + "-" + branch.replacingOccurrences(of: "/", with: "-")
        return store.root.deletingLastPathComponent().appendingPathComponent(folder)
    }

    var body: some View {
        let target = destination ?? suggestedDestination
        SheetForm(title: "New Worktree", message: "A worktree checks out another branch in its own folder, so you can work on both at once. Silver adds it to your projects.",
                  width: 520, action: "Create Worktree", canSubmit: !branch.isEmpty && target != nil, busy: busy, error: error) {
            guard let target else { return }
            Task {
                busy = true
                do {
                    try await store.git.addWorktree(at: target, branch: branch, createBranch: createBranch, base: createBranch ? base : nil)
                    try? await store.reload()
                    dismiss()
                    await library.open(target)
                } catch { self.error = error.localizedDescription }
                busy = false
            }
        } content: {
            Form {
                Picker("Branch", selection: $createBranch) {
                    Text("New branch").tag(true)
                    Text("Existing branch").tag(false)
                }.pickerStyle(.segmented)
                if createBranch {
                    TextField("Name", text: $name, prompt: Text("feature/idea"))
                    Picker("Based on", selection: $base) {
                        Text("\(store.snapshot?.branch ?? "Current branch") (current)").tag(String?.none)
                        ForEach(store.otherBranches) { Text($0.name).tag(Optional($0.name)) }
                    }
                } else {
                    Picker("Branch", selection: $existing) {
                        Text("Choose…").tag(String?.none)
                        ForEach(store.otherBranches.filter { !$0.remote }) { Text($0.name).tag(Optional($0.name)) }
                    }
                }
                LabeledContent("Folder") {
                    Button(target.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Choose…") { chooseDestination() }
                        .lineLimit(1).truncationMode(.middle)
                }
            }.formStyle(.columns)
        }
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.title = "Worktree Folder"
        panel.prompt = "Choose"
        panel.canCreateDirectories = true
        panel.directoryURL = store.root.deletingLastPathComponent()
        panel.nameFieldStringValue = suggestedDestination?.lastPathComponent ?? store.root.lastPathComponent + "-worktree"
        if panel.runModal() == .OK { destination = panel.url }
    }
}

struct RepositorySettingsView: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var remoteName = "origin"
    @State private var remoteURL = ""
    @State private var userName = ""
    @State private var userEmail = ""
    @State private var ignore = ""
    @State private var loaded = false
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        SheetForm(title: "Repository Settings", width: 560, action: "Save", canSubmit: loaded, busy: busy, error: error) {
            Task { await save() }
        } content: {
            TabView {
                Form {
                    TextField("Name", text: $remoteName)
                    TextField("Address", text: $remoteURL, prompt: Text("https://github.com/owner/project.git"))
                    Text("Clear the address to remove this remote.").font(.caption).foregroundStyle(.secondary)
                }.padding().tabItem { Text("Remote") }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Files and folders listed here are left out of Git.").font(.callout).foregroundStyle(.secondary)
                    TextEditor(text: $ignore).font(.system(.body, design: .monospaced))
                        .scrollContentBackground(.hidden).padding(4)
                        .background(.background, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                        .accessibilityLabel("Ignored files")
                }.padding().tabItem { Text("Ignored Files") }
                Form {
                    TextField("Name", text: $userName, prompt: Text("Use global setting"))
                    TextField("Email", text: $userEmail, prompt: Text("Use global setting"))
                    Text("Commits in this repository use these details. Leave them empty to use your global Git identity.").font(.caption).foregroundStyle(.secondary)
                }.padding().tabItem { Text("Git Config") }
            }
            .frame(height: 280)
        }
        .task {
            let remotes = (try? await store.git.remotes()) ?? []
            let primary = remotes.first { $0.name == "origin" } ?? remotes.first
            remoteName = primary?.name ?? "origin"
            remoteURL = primary?.url ?? ""
            userName = await store.git.localConfig("user.name") ?? ""
            userEmail = await store.git.localConfig("user.email") ?? ""
            ignore = (try? await store.git.ignoreFile()) ?? ""
            loaded = true
        }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        do {
            try await store.git.setRemote(name: remoteName, url: remoteURL)
            try await store.git.setLocalConfig("user.name", userName)
            try await store.git.setLocalConfig("user.email", userEmail)
            try await store.git.setIgnoreFile(ignore)
            try? await store.reload()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct PullRequestPreviewView: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var base: String?
    @State private var commits: [GitCommit] = []
    @State private var diff = ""
    @State private var loading = true
    @State private var error: String?

    /// The picked base as the remote knows it, without a remote-tracking prefix.
    private var baseName: String? {
        guard let base, let branch = store.otherBranches.first(where: { $0.name == base }) else { return base }
        guard branch.remote, let slash = base.firstIndex(of: "/") else { return base }
        return String(base[base.index(after: slash)...])
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Preview Pull Request").font(.title2.bold())
                    Text(loading ? "Comparing…" : "\(commits.count) \(commits.count == 1 ? "commit" : "commits") from \(store.currentBranch?.name ?? "this branch")")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Into", selection: $base) {
                    ForEach(store.otherBranches) { Text($0.name).tag(Optional($0.name)) }
                }.frame(maxWidth: 260)
            }.padding(20)
            Divider()
            Group {
                if let error { ContentUnavailableView("Unable to Compare", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if loading && diff.isEmpty { ProgressView() }
                else if diff.isEmpty { ContentUnavailableView("Nothing to Merge", systemImage: "checkmark.circle", description: Text("\(base ?? "The base branch") already has every change on this branch.")) }
                else {
                    HStack(spacing: 0) {
                        List(commits) { commit in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(commit.subject).lineLimit(2)
                                Text("\(commit.author) · \(commit.shortID)").font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 2)
                        }.listStyle(.inset).frame(width: 240)
                        Divider()
                        DiffView(text: diff)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                if store.gitHub != nil {
                    Button("Create Pull Request") { dismiss(); store.createPullRequest(base: baseName) }
                        .keyboardShortcut(.defaultAction).disabled(commits.isEmpty)
                }
            }.padding(16)
        }
        .frame(width: 980, height: 680)
        .onAppear { base = store.defaultBranch.map(\.mergeRef).flatMap { ref in store.otherBranches.contains { $0.name == ref } ? ref : nil } ?? store.otherBranches.first?.name }
        .task(id: base) {
            guard let base else { loading = false; return }
            loading = true
            error = nil
            do {
                let preview = try await store.git.pullRequestPreview(base: base)
                commits = preview.commits
                diff = preview.diff
            } catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}

/// Shown above the change list while a merge, rebase or similar is waiting on the user.
struct OperationBanner: View {
    let store: RepositoryStore
    let operation: GitOperation
    var body: some View {
        let conflicts = store.files.filter(\.isConflicted).count
        HStack(spacing: 10) {
            Image(systemName: conflicts > 0 ? "exclamationmark.triangle.fill" : "arrow.triangle.merge").foregroundStyle(conflicts > 0 ? .orange : .accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(operation.title).font(.callout.weight(.semibold))
                Text(conflicts > 0 ? "\(conflicts) conflicted \(conflicts == 1 ? "file" : "files"). Right-click one to resolve it." + (operation == .squash ? " Then commit the result below." : "") : "All conflicts resolved.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(operation.abortTitle) { store.pendingAbort = operation }
            // A squash is finished with an ordinary commit once its conflicts are resolved.
            if operation != .squash {
                Button(operation.continueTitle) { Task { await store.continueOperation() } }
                    .buttonStyle(.borderedProminent).disabled(conflicts > 0)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background((conflicts > 0 ? Color.orange : Color.accentColor).opacity(0.08))
        .disabled(store.isBusy)
    }
}

struct StashBanner: View {
    let store: RepositoryStore
    let stash: GitStashEntry
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Stashed Changes").font(.callout.weight(.semibold))
                Text(stash.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Discard…") { store.pendingStashDiscard = stash }
            Button("Restore") { Task { await store.restoreStash() } }
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
        .disabled(store.isBusy || store.isGenerating)
    }
}

struct StashedCommitsBanner: View {
    let store: RepositoryStore
    let stashed: GitStashedCommits
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "tray.full").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(stashed.commits.count == 1 ? "1 Stashed Commit" : "\(stashed.commits.count) Stashed Commits").font(.callout.weight(.semibold))
                Text(stashed.commits.first?.subject ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.help(stashed.commits.map(\.subject).joined(separator: "\n"))
            Spacer(minLength: 4)
            Button("Discard…") { store.pendingStashedCommitsDiscard = stashed }
            Button("Restore") { Task { await store.restoreStashedCommits() } }
        }
        .controlSize(.small)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
        .disabled(store.isBusy || store.isGenerating || store.operation != nil)
    }
}

/// Sits above History's list while it shows the commits that differ from another branch.
struct ComparisonBar: View {
    @Bindable var store: RepositoryStore
    let comparison: GitComparison
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Compared with \(comparison.branch)", systemImage: "arrow.left.arrow.right").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { store.endComparison() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Stop comparing")
            }
            Picker("Commits", selection: $store.comparisonShowsAhead) {
                Text("Behind (\(comparison.behind.count))").tag(false)
                Text("Ahead (\(comparison.ahead.count))").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: store.comparisonShowsAhead) { store.selectedCommitID = store.commits.first?.id }
            if !comparison.behind.isEmpty {
                Button("Merge \(comparison.branch) into \(store.currentBranch?.name ?? "Current Branch")") {
                    Task { await store.merge(comparison.branch, squash: false); store.endComparison() }
                }.controlSize(.small).disabled(store.isBusy || store.operation != nil)
            }
        }.padding(.horizontal, 14).padding(.bottom, 12)
    }
}


/// The sheets and confirmations behind the Repository and Branch menus, plus the repository's alerts.
struct RepositoryDialogs: ViewModifier {
    @Bindable var store: RepositoryStore
    func body(content: Content) -> some View {
        content
            .sheet(item: $store.sheet) { sheet in
                switch sheet {
                case .renameBranch: RenameBranchView(store: store)
                case .merge: BranchPickerSheet(store: store, purpose: .merge)
                case .squashMerge: BranchPickerSheet(store: store, purpose: .squash)
                case .rebase: BranchPickerSheet(store: store, purpose: .rebase)
                case .compare: BranchPickerSheet(store: store, purpose: .compare)
                case .newWorktree: NewWorktreeView(store: store)
                case .settings: RepositorySettingsView(store: store)
                case .pullRequest: PullRequestPreviewView(store: store)
                }
            }
            .confirmationDialog("Delete “\(store.pendingBranchDeletion ?? "")”?", isPresented: Binding(get: { store.pendingBranchDeletion != nil }, set: { if !$0 { store.pendingBranchDeletion = nil } }), titleVisibility: .visible, presenting: store.pendingBranchDeletion) { name in
                Button("Delete Branch", role: .destructive) { Task { await store.deleteBranch(name, deleteRemote: false) } }
                if store.currentBranch?.name == name, store.currentBranch?.upstream.isEmpty == false {
                    Button("Delete Branch and Remote Branch", role: .destructive) { Task { await store.deleteBranch(name, deleteRemote: true) } }
                }
                Button("Cancel", role: .cancel) { }
            } message: { _ in Text("Silver switches to \(store.defaultBranch?.name ?? "the default branch") first. Commits that aren’t on any other branch will no longer be reachable.") }
            .confirmationDialog("Force push “\(store.currentBranch?.name ?? "this branch")”?", isPresented: $store.pendingForcePush, titleVisibility: .visible) {
                Button("Force Push", role: .destructive) { Task { await store.forcePush() } }
                Button("Cancel", role: .cancel) { }
            } message: { Text("The remote branch is replaced with your local history. Commits on the remote that you don’t have locally are removed. Silver refuses if someone pushed since your last fetch.") }
            .modifier(RepositoryConfirmations(store: store))
    }
}

private struct RepositoryConfirmations: ViewModifier {
    @Bindable var store: RepositoryStore
    private var alertTitle: String { store.error != nil ? "Git Operation Failed" : store.noticeTitle ?? "Changes Need Attention" }
    private var showingAlert: Binding<Bool> {
        Binding(get: { store.error != nil || store.notice != nil }, set: { if !$0 { store.error = nil; store.notice = nil; store.noticeTitle = nil } })
    }
    func body(content: Content) -> some View {
        content
            .confirmationDialog(store.pendingAbort?.abortTitle ?? "Abort?", isPresented: Binding(get: { store.pendingAbort != nil }, set: { if !$0 { store.pendingAbort = nil } }), titleVisibility: .visible, presenting: store.pendingAbort) { operation in
                Button(operation.abortTitle, role: .destructive) { Task { await store.abortOperation(operation) } }
                Button("Cancel", role: .cancel) { }
            } message: { _ in Text("The branch goes back to how it was before you started. Conflict resolutions you’ve made are lost.") }
            .confirmationDialog("Discard stashed changes?", isPresented: Binding(get: { store.pendingStashDiscard != nil }, set: { if !$0 { store.pendingStashDiscard = nil } }), titleVisibility: .visible, presenting: store.pendingStashDiscard) { stash in
                Button("Discard Stash", role: .destructive) { Task { await store.discardStash(stash) } }
                Button("Cancel", role: .cancel) { }
            } message: { _ in Text("The stashed changes are deleted and can’t be restored from Silver.") }
            .confirmationDialog("Discard stashed commits?", isPresented: Binding(get: { store.pendingStashedCommitsDiscard != nil }, set: { if !$0 { store.pendingStashedCommitsDiscard = nil } }), titleVisibility: .visible, presenting: store.pendingStashedCommitsDiscard) { stashed in
                Button(stashed.commits.count == 1 ? "Discard Commit" : "Discard \(stashed.commits.count) Commits", role: .destructive) { Task { await store.discardStashedCommits(stashed) } }
                Button("Cancel", role: .cancel) { }
            } message: { _ in Text("The stashed commits are deleted and can’t be restored from Silver.") }
            .confirmationDialog("Publish “\(store.snapshot?.branch ?? "this branch")”?", isPresented: Binding(get: { store.pendingPublish != nil }, set: { if !$0 { store.pendingPublish = nil } }), titleVisibility: .visible, presenting: store.pendingPublish) { _ in
                Button("Publish & Push") { Task { await store.publishBranch() } }
                Button("Cancel", role: .cancel) { store.createPullRequestAfterPublish = false }
            } message: { remote in Text("This branch isn’t on a remote yet. Silver can push it to \(remote) and track it from now on.") }
            .alert(alertTitle, isPresented: showingAlert) {
                Button("OK") { store.error = nil; store.notice = nil; store.noticeTitle = nil }
            } message: { Text(store.error ?? store.notice ?? "") }
    }
}
