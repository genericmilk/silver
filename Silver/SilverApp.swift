import SwiftUI
import UniformTypeIdentifiers

@main
struct SilverApp: App {
    @State private var library = LibraryStore()
    @State private var preferences = Preferences()

    var body: some Scene {
        Window("Silver", id: "main") {
            RootView()
                .environment(library)
                .environment(preferences)
                .tint(preferences.accent.color)
                .font(.system(size: preferences.layout.interfaceSize, design: preferences.layout.fontDesign))
                .environment(\.defaultMinListRowHeight, preferences.layout.rowHeight)
                .preferredColorScheme(preferences.scheme)
                .frame(minWidth: 980, minHeight: 640)
                .task { preferences.updateDockIcon() }
                .onOpenURL { url in Task { await library.open(url) } }
        }
        .defaultSize(width: 1180, height: 780)
        .windowToolbarStyle(.unified)
        .commands {
            RepositoryCommands(library: library, preferences: preferences)
            CommandGroup(replacing: .newItem) {
                Button("Open Repository…", action: library.chooseRepository).keyboardShortcut("o")
                Button("Clone Repository…") { library.showClone = true }.keyboardShortcut("o", modifiers: [.command, .shift])
                Button("New Repository…", action: library.createRepository).keyboardShortcut("n")
                Divider()
                Button("Project Library") { library.closeProject() }.keyboardShortcut("l", modifiers: [.command, .shift])
                    .disabled(library.activeProject == nil)
            }
        }
        Settings {
            SettingsView().environment(preferences)
                .tint(preferences.accent.color)
                .preferredColorScheme(preferences.scheme)
        }
    }
}

struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(Preferences.self) private var preferences
    var body: some View {
        @Bindable var library = library
        Group {
            if let project = library.activeProject {
                RepositoryView(project: project).id(project.id)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985)), removal: .opacity))
            } else {
                ProjectPickerView()
                    .transition(.opacity)
            }
        }
        .background(WindowContentLayout())
        .background(ExitFullScreenOnLibrary(showingLibrary: library.activeProject == nil, enabled: preferences.layout.exitFullScreenOnLibrary))
        .sheet(isPresented: $library.showClone, onDismiss: {
            if let url = library.clonedRepository {
                library.clonedRepository = nil
                Task { await library.open(url) }
            }
        }) { CloneView() }
        .fileImporter(isPresented: $library.showOpenPanel, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): Task { await library.open(url) }
            case .failure(let error): library.error = error.localizedDescription
            }
        }
        .confirmationDialog("Remove “\(library.pendingRemoval?.name ?? "")” from Silver?", isPresented: Binding(get: { library.pendingRemoval != nil }, set: { if !$0 { library.pendingRemoval = nil } }), titleVisibility: .visible, presenting: library.pendingRemoval) { project in
            Button("Remove") { library.remove(project, movingToTrash: false) }
            Button("Remove and Move to Trash", role: .destructive) { library.remove(project, movingToTrash: true) }
            Button("Cancel", role: .cancel) { }
        } message: { project in Text("Removing only takes the project out of Silver. Moving it to the Trash also puts the folder at \(project.displayPath) in the Trash.") }
        .sheet(item: $library.editingProject) { project in ProjectEditor(project: project) }
        .sheet(item: $library.pendingProject) { project in ProjectEditor(project: project, isAdding: true) }
        .alert("Unable to Open Repository", isPresented: Binding(get: { library.error != nil }, set: { if !$0 { library.error = nil } })) {
            Button("OK") { library.error = nil }
        } message: { Text(library.error ?? "") }
    }
}

struct RepositoryCommands: Commands {
    let library: LibraryStore
    let preferences: Preferences
    @FocusedValue(\.repositoryStore) private var store
    @AppStorage(ExternalApps.editorKey) private var editorChoice = ""
    @AppStorage(ExternalApps.agentKey) private var agentChoice = ""
    @AppStorage(ExternalApps.terminalKey) private var terminalChoice = ""

    var body: some Commands {
        // ⌘P is Push, as in other Git apps, so switching projects lives on ⌘T (and ⌘K, handled in RepositoryView).
        CommandGroup(replacing: .printItem) {
            Button("Switch Project…") { store?.showProjectSwitcher.toggle() }
                .keyboardShortcut("t")
                .disabled(store == nil || store?.isBusy == true || store?.isGenerating == true)
        }
        CommandGroup(after: .sidebar) {
            Button(store?.sidebarVisible == false ? "Show Sidebar" : "Hide Sidebar") { store?.sidebarVisible.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .option]).disabled(store == nil)
            Button("Refresh") { Task { await store?.refresh() } }
                .keyboardShortcut("r", modifiers: [.command, .option]).disabled(store?.isReady != true)
        }
        CommandMenu("Repository") { repositoryMenu }
        CommandMenu("Branch") { branchMenu }
    }

    private var ready: Bool { store?.isReady == true }
    private var onBranch: Bool { store?.currentBranch != nil }
    private var gitHub: Bool { store?.gitHub != nil }
    private var hasChanges: Bool { store?.files.isEmpty == false }

    @ViewBuilder private var repositoryMenu: some View {
        let _ = (editorChoice, agentChoice, terminalChoice)
        Button("Push") { Task { await store?.push(publish: preferences.layout.publishBranchesOnPush) } }
            .keyboardShortcut("p").disabled(!ready || !onBranch)
        Button("Pull") { Task { await store?.pull() } }
            .keyboardShortcut("p", modifiers: [.command, .shift]).disabled(!ready || !onBranch)
        Button("Fetch") { Task { await store?.fetch() } }
            .keyboardShortcut("t", modifiers: [.command, .shift]).disabled(!ready)
        Button("Force Push…") { store?.pendingForcePush = true }
            .disabled(!ready || store?.hasDiverged != true)
        Button("Remove…") {
            // ⌘⌫ still deletes to the start of the line while typing.
            if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable { text.deleteToBeginningOfLine(nil); return }
            library.pendingRemoval = library.activeProject
        }
        .keyboardShortcut(.delete, modifiers: .command).disabled(library.activeProject == nil || store?.isBusy == true)
        Divider()
        Button("View on GitHub") { store?.openOnGitHub(\.webURL) }
            .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!gitHub)
        Button("Open in \(ExternalApps.terminal?.name ?? "Terminal")") { store?.openInTerminal() }
            .keyboardShortcut("`", modifiers: .control).disabled(store == nil)
        Button("Show in Finder") { store?.showInFinder() }
            .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(store == nil)
        Button("Open in \(ExternalApps.editor?.name ?? "External Editor")") { store?.openInEditor() }
            .keyboardShortcut("a", modifiers: [.command, .shift]).disabled(store == nil || ExternalApps.editor == nil)
        Button("Open in \(ExternalApps.agent.name)") { store?.openInAgent() }
            .keyboardShortcut("j", modifiers: [.command, .shift]).disabled(store == nil)
        Button("Open With…") { store?.openWith() }
            .keyboardShortcut("a", modifiers: [.command, .shift, .option]).disabled(store == nil)
        Divider()
        Button("Create Issue on GitHub") { store?.openOnGitHub(\.newIssueURL) }
            .keyboardShortcut("i").disabled(!gitHub)
        Divider()
        Button("New Worktree…") { store?.sheet = .newWorktree }
            .keyboardShortcut("w", modifiers: [.command, .shift]).disabled(!ready)
        Divider()
        Button("Repository Settings…") { store?.sheet = .settings }
            .disabled(!ready)
    }

    @ViewBuilder private var branchMenu: some View {
        let isDefault = store?.isOnDefaultBranch == true
        let idle = ready && store?.operation == nil
        Button("New Branch…") { store?.showNewBranch = true }
            .keyboardShortcut("n", modifiers: [.command, .shift]).disabled(!ready)
        Button("Rename…") { store?.sheet = .renameBranch }
            .keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!idle || !onBranch || isDefault)
        Button("Delete…") { store?.pendingBranchDeletion = store?.currentBranch?.name }
            .keyboardShortcut("d", modifiers: [.command, .shift]).disabled(!idle || !onBranch || isDefault || store?.defaultBranch == nil)
        Divider()
        Button("Discard All Changes…") {
            // The confirmation lives in the Changes view.
            if let store { store.section = .changes; store.pendingDiscard = DiscardRequest(files: store.files, includingStaged: true) }
        }
            .keyboardShortcut(.delete, modifiers: [.command, .shift]).disabled(!ready || !hasChanges)
        Button("Stash All Changes") { Task { await store?.stashAll() } }
            .keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!idle || !hasChanges || !onBranch)
        Button("Stash Latest Commit") { if let store, let commit = store.snapshot?.commits.first { Task { await store.stashCommits(through: commit) } } }
            .disabled(!idle || (store?.stashableCommitCount ?? 0) == 0)
        Button("Restore Stashed Commits") { Task { await store?.restoreStashedCommits() } }
            .disabled(!idle || store?.snapshot?.stashedCommits == nil)
        Divider()
        Button("Update from \(store?.defaultBranch?.name ?? "main")") { Task { await store?.updateFromDefaultBranch() } }
            .keyboardShortcut("u", modifiers: [.command, .shift]).disabled(!idle || !onBranch || isDefault || store?.defaultBranch == nil)
        Button("Compare to Branch") { store?.sheet = .compare }
            .keyboardShortcut("b", modifiers: [.command, .shift]).disabled(!ready)
        Button("Merge into Current Branch…") { store?.sheet = .merge }
            .keyboardShortcut("m", modifiers: [.command, .shift]).disabled(!idle || !onBranch)
        Button("Squash and Merge into Current Branch…") { store?.sheet = .squashMerge }
            .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!idle || !onBranch)
        Button("Rebase Current Branch…") { store?.sheet = .rebase }
            .keyboardShortcut("e", modifiers: [.command, .shift]).disabled(!idle || !onBranch)
        Divider()
        Button("Compare on GitHub") { if let branch = store?.remoteBranchName ?? store?.currentBranch?.name { store?.openOnGitHub { $0.compareURL(branch: branch) } } }
            .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!gitHub || !onBranch)
        Button("View Branch on GitHub") { if let branch = store?.remoteBranchName ?? store?.currentBranch?.name { store?.openOnGitHub { $0.treeURL(branch: branch) } } }
            .keyboardShortcut("b", modifiers: [.command, .option]).disabled(!gitHub || !onBranch || store?.remoteBranchName == nil)
        Button("Preview Pull Request") { store?.sheet = .pullRequest }
            .keyboardShortcut("p", modifiers: [.command, .option]).disabled(!ready || !onBranch || isDefault)
        Button("Create Pull Request") { store?.createPullRequest() }
            .keyboardShortcut("r").disabled(!ready || !gitHub || !onBranch || isDefault)
    }
}
