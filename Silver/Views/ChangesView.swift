import SwiftUI

struct ChangesView: View {
    @Bindable var store: RepositoryStore
    @Environment(Preferences.self) private var preferences
    @Environment(LibraryStore.self) private var library
    @State private var justCommitted = false
    var body: some View {
        ResizableSplit(autosave: "changesListWidth", defaultWidth: 340, range: 280...560, trailingMinWidth: 350) {
            VStack(spacing: 0) {
                HStack {
                    Text("Changes").font(.headline)
                    Spacer(minLength: 4)
                    repositoryActions
                    Menu {
                        Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: store.git.url.path) }
                        Button("Copy Repository Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(store.git.url.path, forType: .string) }
                        Button("Customise Project…") { library.editingProject = library.activeProject }
                        SettingsLink { Text("Settings…") }
                        Divider()
                        bulkActions
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(store.isBusy)
                }.padding(.horizontal, 16).padding(.leading, store.sidebarVisible ? 0 : 84)
                    .frame(height: 52).contentShape(Rectangle()).simultaneousGesture(WindowDragGesture())
                Divider()
                if let operation = store.operation {
                    OperationBanner(store: store, operation: operation)
                    Divider()
                }
                if let stash = store.snapshot?.stash {
                    StashBanner(store: store, stash: stash)
                    Divider()
                }
                if store.files.isEmpty {
                    ContentUnavailableView {
                        Label(store.hasLoaded ? "All up to date" : "Opening repository", systemImage: store.hasLoaded ? "checkmark.circle" : "folder")
                    } description: {
                        Text(store.hasLoaded ? "Changes you make will appear here." : "Reading your working tree…")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        HStack {
                            Toggle("All Changes", isOn: Binding(
                                get: { store.checkedFiles.count == store.files.count },
                                set: { store.selection.setAll($0) }
                            )).toggleStyle(.checkbox)
                            Spacer()
                            Text("\(store.checkedFiles.count) of \(store.files.count)").font(.caption).foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: Double(store.checkedFiles.count)))
                                .animation(preferences.motion(), value: store.checkedFiles.count)
                        }.padding(.horizontal, 16).padding(.vertical, 10)
                            .contentShape(Rectangle())
                            .contextMenu { bulkActions }
                            .disabled(store.isBusy || store.isGenerating)
                        List(selection: $store.selectedFileID) {
                            ForEach(store.files) { file in fileRow(file) }
                        }.listStyle(.inset)
                            .animation(preferences.motion(), value: store.files.map(\.id))
                    }
                }
                ResizeHandle(axis: .vertical, size: Binding(get: { preferences.layout.commitEditorHeight }, set: { preferences.layout.commitEditorHeight = $0 }), range: 60...300, defaultSize: 80, growsTowardStart: true)
                commitComposer.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }
        } trailing: {
            WorkingDiffView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: store.commitsMade) {
            withAnimation(preferences.motion(.spring(duration: 0.4, bounce: 0.3))) { justCommitted = true }
            Task {
                try? await Task.sleep(for: .seconds(1.8))
                withAnimation(preferences.motion(.easeOut(duration: 0.3))) { justCommitted = false }
            }
        }
        .confirmationDialog(store.pendingDiscard?.title ?? "Discard changes?", isPresented: Binding(get: { store.pendingDiscard != nil }, set: { if !$0 { store.pendingDiscard = nil } }), titleVisibility: .visible, presenting: store.pendingDiscard) { request in
            Button("Discard Changes", role: .destructive) { Task { await store.discard(request) } }
            Button("Cancel", role: .cancel) { }
        } message: { request in Text(request.message) }
        .confirmationDialog(store.pendingRecovery?.title ?? "Files are missing", isPresented: Binding(get: { store.pendingRecovery != nil }, set: { if !$0 { store.pendingRecovery = nil } }), titleVisibility: .visible, presenting: store.pendingRecovery) { recovery in
            if recovery.others > 0 {
                Button(recovery.skipTitle) { Task { await store.resolve(recovery, with: .skip) } }
            }
            if !recovery.tracked.isEmpty {
                Button(recovery.deletionTitle) { Task { await store.resolve(recovery, with: .commitDeletion) } }
                Button(recovery.restoreTitle) { Task { await store.resolve(recovery, with: .restore) } }
            }
            Button("Refresh Changes") { Task { await store.resolve(recovery, with: .refresh) } }
            Button("Cancel", role: .cancel) { }
        } message: { recovery in Text(recovery.message) }
    }

    private var canCommit: Bool {
        !store.checkedFiles.isEmpty && !store.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !store.isBusy && !store.isGenerating && !store.files.contains(where: \.isConflicted) && store.operation == nil
    }

    private func commit(push: Bool) {
        guard canCommit else { return }
        Task { await store.commit(push: push, publish: preferences.layout.publishBranchesOnPush) }
    }

    /// The commit button follows the Committing settings: its main action, and optionally the
    /// other action in a menu beside it. ⌘↩ and ⇧⌘↩ always run the main and other action.
    @ViewBuilder private var commitButton: some View {
        let pushes = preferences.layout.commitPushes
        let title = pushes ? "Commit & Push" : "Commit"
        Group {
            if preferences.layout.showAlternateCommitAction {
                Menu {
                    Button(pushes ? "Commit" : "Commit & Push") { commit(push: !pushes) }
                } label: { Text(title) } primaryAction: { commit(push: pushes) }
                    .menuStyle(.button).fixedSize()
            } else {
                Button(title) { commit(push: pushes) }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canCommit)
        .help(pushes ? "Commit and push (⌘↩). Commit only (⇧⌘↩)." : "Commit (⌘↩). Commit and push (⇧⌘↩).")
        .background {
            // Invisible buttons carry the shortcuts so they work whichever form the button takes.
            Group {
                Button("") { commit(push: pushes) }.keyboardShortcut(.return, modifiers: .command)
                Button("") { commit(push: !pushes) }.keyboardShortcut(.return, modifiers: [.command, .shift])
            }.opacity(0).allowsHitTesting(false).accessibilityHidden(true).disabled(!canCommit)
        }
    }

    private var repositoryActions: some View {
        HStack(spacing: 9) {
            Button { Task { await store.fetch() } } label: {
                Image(systemName: "arrow.triangle.2.circlepath").symbolEffect(.rotate, isActive: animating("Fetching…"))
            }.help("Fetch")
            Button { Task { await store.pull() } } label: {
                Image(systemName: "arrow.down").symbolEffect(.pulse, isActive: animating("Pulling…"))
            }.help("Pull")
            Button { Task { await store.push(publish: preferences.layout.publishBranchesOnPush) } } label: {
                Image(systemName: "arrow.up").symbolEffect(.pulse, isActive: animating("Pushing…"))
            }.help("Push")
            Button { Task { await store.refresh() } } label: {
                Image(systemName: "arrow.clockwise").symbolEffect(.rotate, isActive: animating("Refreshing…"))
            }.help("Refresh (⌥⌘R)")
        }.buttonStyle(.borderless).controlSize(.small).disabled(store.isBusy || store.isGenerating)
    }

    /// Actions on every changed file, shared by the ellipsis menu and the All Changes header's context menu.
    @ViewBuilder private var bulkActions: some View {
        Button("Check All") { store.selection.setAll(true) }.disabled(store.checkedFiles.count == store.files.count)
        Button("Uncheck All") { store.selection.setAll(false) }.disabled(store.checkedFiles.isEmpty)
        Divider()
        Button("Stage All", action: { Task { await store.stageAll() } }).disabled(store.unstaged.isEmpty)
        Button("Unstage All", action: { Task { await store.unstageAll() } }).disabled(store.staged.isEmpty)
        Divider()
        Button("Discard All Changes…", role: .destructive) { store.pendingDiscard = DiscardRequest(files: store.files, includingStaged: true) }.disabled(store.files.isEmpty)
    }

    private func animating(_ activity: String) -> Bool { preferences.animationsEnabled && store.isBusy && store.activity == activity }

    private func fileRow(_ file: GitFile) -> some View {
        HStack(spacing: 8) {
            Toggle("Include \(file.path)", isOn: Binding(
                get: { store.selection.checked.contains(file.path) },
                set: { store.selection.set(file.path, checked: $0) }
            )).labelsHidden().toggleStyle(.checkbox).disabled(store.isBusy || store.isGenerating)
            Image(systemName: file.isConflicted ? "exclamationmark.triangle" : fileMediaSymbol(file.path)).foregroundStyle(file.isConflicted ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text((file.path as NSString).lastPathComponent).lineLimit(1)
                let parent = (file.path as NSString).deletingLastPathComponent
                if preferences.layout.showFilePaths, !parent.isEmpty { Text(parent).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: 2)
            if preferences.layout.showFileStatus || file.isConflicted { FileStatusBadge(file: file) }
        }
        .padding(.vertical, preferences.layout.rowPadding)
        .padding(.horizontal, 4)
        .tag(file.id)
        .contentShape(Rectangle())
        .contextMenu {
            if file.isConflicted {
                Button(store.operation == .rebase ? "Keep Your Commit’s Version" : "Keep \(store.currentBranch?.name ?? "Current Branch")’s Version") { Task { await store.resolveConflict(file, keepingCurrent: true) } }
                Button(store.operation == .rebase ? "Use the Base Branch’s Version" : "Use the Incoming Version") { Task { await store.resolveConflict(file, keepingCurrent: false) } }
                Button("Mark as Resolved") { Task { await store.markResolved(file) } }
                Divider()
            } else {
                Button(file.isStaged ? "Unstage" : "Stage") { Task { if file.isStaged { await store.unstage(file) } else { await store.stage(file) } } }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.git.url.appendingPathComponent(file.path)]) }
            Divider()
            Button("Discard Changes…", role: .destructive) {
                store.pendingDiscard = DiscardRequest(files: [file], includingStaged: true)
            }.disabled(store.isBusy)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "View Changes") { store.selectedFileID = file.id }
    }

    private var commitComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Commit").font(.headline)
                Spacer()
                if store.isGenerating { ProgressView().controlSize(.small) }
                Button { Task { await store.generate(using: preferences) } } label: {
                    Label {
                        Text("Write")
                    } icon: {
                        Image(systemName: "sparkles").symbolEffect(.variableColor.iterative, isActive: store.isGenerating && preferences.animationsEnabled)
                    }
                }
                    .controlSize(.small)
                    .disabled(store.checkedFiles.isEmpty || store.isGenerating || store.isBusy)
                    .help("Write a commit message with \(preferences.provider.name)")
            }
            TextField("Summary", text: $store.summary, axis: .vertical)
                .lineLimit(1...3).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Commit summary")
            TextEditor(text: $store.commitBody)
                .font(.body).frame(height: preferences.layout.commitEditorHeight)
                .scrollContentBackground(.hidden)
                .padding(5).background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topLeading) {
                    if store.commitBody.isEmpty { Text("Description (optional)").foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.vertical, 8).allowsHitTesting(false) }
                }
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .accessibilityLabel("Commit description")
            if preferences.provider != .apple {
                Text("Write sends selected changes to \(preferences.provider.name).")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Group {
                    if justCommitted {
                        Label(store.lastCommitPushed ? "Committed & Pushed" : "Committed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            .transition(.push(from: .bottom))
                    } else {
                        Text("\(store.checkedFiles.count) selected").foregroundStyle(.secondary)
                            .transition(.push(from: .bottom))
                    }
                }.font(.caption)
                Spacer()
                commitButton
                    .overlay {
                        ParticleBurst(trigger: store.commitsMade, color: ((preferences.layout.useProjectAccent ? library.activeProject?.color : nil) ?? preferences.accent).nsColor, enabled: preferences.animationsEnabled)
                            .frame(width: 240, height: 180)
                            .allowsHitTesting(false)
                    }
            }
        }.padding(16).disabled(store.isBusy || store.isGenerating)
    }
}

struct WorkingDiffView: View {
    let store: RepositoryStore
    @State private var text = ""
    @State private var media: MediaComparison?
    @State private var loading = false
    @State private var error: String?
    private var identity: String { "\(store.selectedFileID ?? "")-\(store.revision)" }
    var body: some View {
        VStack(spacing: 0) {
            if let file = store.selectedFile {
                HStack {
                    Label(file.path, systemImage: fileMediaSymbol(file.path)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    FileStatusBadge(file: file)
                    Menu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.git.url.appendingPathComponent(file.path)]) }
                        Button("Discard Changes…", role: .destructive) {
                            store.pendingDiscard = DiscardRequest(files: [file], includingStaged: true)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().disabled(store.isBusy)
                }.font(.callout).padding(.horizontal, 14).frame(height: 52)
                    .contentShape(Rectangle()).simultaneousGesture(WindowDragGesture())
                Divider()
                if let error { ContentUnavailableView("Unable to Show Changes", systemImage: "exclamationmark.triangle", description: Text(error)) }
                else if let media { MediaComparisonView(comparison: media).id(identity) }
                else if loading && text.isEmpty { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                // The previous diff stays up while the next one loads, then cross-fades in.
                else { DiffView(text: text).overlay(alignment: .topTrailing) { if loading { DelayedSpinner() } } }
            } else {
                ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass", description: Text("Review changes before your next commit."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: identity) {
            guard let file = store.selectedFile else { return }
            loading = true
            error = nil
            if media != nil { media = nil; text = "" }
            do {
                let comparison = await store.git.mediaComparison(file: file)
                guard !Task.isCancelled else { return }
                if let comparison {
                    text = ""
                    media = comparison
                    loading = false
                    return
                }
                let result = try await store.git.changesDiff(file: file)
                guard !Task.isCancelled else { return }
                text = result
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }
}

func fileMediaSymbol(_ path: String) -> String {
    switch MediaKind.detect(path: path) { case .image: "photo"; case .audio: "waveform"; case nil: "doc.text" }
}

/// A small spinner that only appears when loading takes long enough to notice.
struct DelayedSpinner: View {
    @State private var visible = false
    var body: some View {
        ProgressView().controlSize(.small).padding(10)
            .opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.easeIn(duration: 0.15)) { visible = true }
            }
    }
}

/// A small coloured box holding the file's status letter, e.g. a green A for added or a red D for deleted.
struct FileStatusBadge: View {
    let file: GitFile
    private var color: Color {
        switch file.statusCode {
        case "A", "N": .green
        case "D": .red
        case "R": .blue
        case "!": .purple
        default: .orange
        }
    }
    var body: some View {
        Text(file.statusCode)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: 16, height: 16)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(color.opacity(0.55), lineWidth: 1))
            .help(file.status)
            .accessibilityLabel(file.status)
    }
}
