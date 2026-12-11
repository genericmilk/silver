import SwiftUI

struct RepositoryView: View {
    let project: Project
    @Environment(LibraryStore.self) private var library
    @Environment(Preferences.self) private var preferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: RepositoryStore
    /// Raised once an operation has run long enough to be worth a progress bar.
    @State private var showActivity = false
    @AppStorage("sidebarWidth") private var savedSidebarWidth = 220.0
    private let sidebarWidthRange: ClosedRange<Double> = 180...420

    init(project: Project) {
        self.project = project
        _store = State(initialValue: RepositoryStore(url: project.url))
    }

    var body: some View {
        HStack(spacing: 0) {
            if store.sidebarVisible {
                HStack(spacing: 0) {
                    sidebar.frame(width: currentSidebarWidth)
                        .background(.ultraThinMaterial)
                        .ignoresSafeArea(.container, edges: .top)
                    ResizeHandle(size: $savedSidebarWidth, range: sidebarWidthRange, defaultSize: 220)
                        .ignoresSafeArea(.container, edges: .top)
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                Group {
                    switch store.section {
                    case .changes: ChangesView(store: store)
                    case .history: HistoryView(store: store)
                    case .branches: BranchesView(store: store)
                    }
                }
                .id(store.section)
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let progress = store.pushProgress {
                    Divider()
                    PushProgressView(store: store, progress: progress)
                } else if showActivity && store.isBusy {
                    Divider()
                    ActivityProgressView(store: store)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(preferences.motion(.smooth(duration: 0.2)), value: showActivity)
            .task(id: store.isBusy) {
                // Quick operations finish before the bar would appear, so it doesn't flicker.
                guard store.isBusy else { showActivity = false; return }
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { showActivity = store.isBusy }
            }
            .frame(minWidth: 650, maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .top)
        }
        .animation(preferences.motion(.smooth(duration: 0.32)), value: store.sidebarVisible)
        .animation(preferences.motion(.smooth(duration: 0.22)), value: store.section)
        .background(FullScreenOnOpen(enabled: preferences.layout.fullScreenOnOpen))
        .navigationTitle(project.name)
        .toolbar { ToolbarSpacer(.flexible) }
        .toolbar(removing: .title)
        .toolbar(removing: .sidebarToggle)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .ignoresSafeArea(.container, edges: .top)
        .task {
            var opening = Transaction()
            opening.disablesAnimations = true
            withTransaction(opening) {
                store.section = RepositorySection(rawValue: preferences.layout.defaultSection) ?? .changes
                store.sidebarVisible = preferences.layout.sidebarInitiallyVisible
            }
            await store.refresh()
        }
        .tint(preferences.layout.useProjectAccent ? project.color.color : preferences.accent.color)
        .onChange(of: preferences.layout.sidebarInitiallyVisible) { store.sidebarVisible = preferences.layout.sidebarInitiallyVisible }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await store.refresh() } } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await store.refresh() } }
        .sheet(isPresented: $store.showNewBranch) { NewBranchView(store: store) }
        .modifier(RepositoryDialogs(store: store))
        .confirmationDialog("Bring your changes to \(store.pendingBranch?.name ?? "this branch")?", isPresented: Binding(get: { store.pendingBranch != nil }, set: { if !$0 { store.pendingBranch = nil } }), titleVisibility: .visible, presenting: store.pendingBranch) { branch in
            Button("Bring Changes") { Task { await store.bringChanges(to: branch) } }
            Button("Cancel", role: .cancel) { }
        } message: { _ in Text("Your uncommitted work can be brought to the other branch. If changes overlap, Silver keeps a backup while you resolve them.") }
        .overlay(alignment: .topLeading) {
            // With the sidebar hidden, anchor the switcher just below the traffic lights.
            Color.clear.frame(width: 1, height: 1)
                .padding(.leading, 44).padding(.top, preferences.windowFullScreen ? 8 : 40)
                .popover(isPresented: Binding(get: { store.showProjectSwitcher && !store.sidebarVisible }, set: { store.showProjectSwitcher = $0 }), arrowEdge: .bottom) { ProjectSwitcherView() }
                .allowsHitTesting(false)
        }
        .background {
            // ⌘K also opens the switcher, as in other apps' quick switchers. The menu item shows ⌘T.
            Button("") { store.showProjectSwitcher.toggle() }.keyboardShortcut("k")
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                .disabled(store.isBusy || store.isGenerating)
        }
        .focusedSceneValue(\.repositoryStore, store)
    }

    private var currentSidebarWidth: CGFloat {
        min(max(savedSidebarWidth, sidebarWidthRange.lowerBound), sidebarWidthRange.upperBound)
    }

    // A plain stack rather than a sidebar List: the List's rows didn't follow the sidebar's width, so labels
    // truncated at the same point no matter how wide the sidebar was dragged.
    private var sidebar: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                SidebarHeader(title: "Repository")
                ForEach(RepositorySection.allCases.filter { $0 != .branches || !preferences.layout.showSidebarBranches }) { section in
                    SidebarRow(title: section.rawValue, symbol: section.symbol, selected: store.section == section) {
                        store.section = section
                    } trailing: {
                        if section == .changes {
                            Text("\(store.files.count)").font(.system(size: max(11, preferences.layout.interfaceSize - 2))).monospacedDigit().foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: Double(store.files.count)))
                                .animation(preferences.motion(), value: store.files.count)
                                .accessibilityLabel("\(store.files.count) changed files")
                        }
                    }
                }
                if preferences.layout.showSidebarBranches {
                    Button { store.section = .branches } label: { SidebarHeader(title: "Branches") }
                        .buttonStyle(.plain).help("Show all branches")
                    ForEach((store.snapshot?.branches ?? []).filter { !$0.remote }.prefix(12)) { branch in
                        SidebarRow(title: branch.name, symbol: "arrow.triangle.branch", truncation: .middle) {
                            Task { await store.switchBranch(branch) }
                        } trailing: {
                            if branch.current {
                                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .help(branch.name)
                        .accessibilityValue(branch.current ? "Current branch" : "")
                        .disabled(store.isBusy)
                    }
                    SidebarRow(title: "New Branch…", symbol: "plus") { store.showNewBranch = true } trailing: { EmptyView() }
                        .foregroundStyle(.secondary).disabled(store.isBusy)
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .safeAreaInset(edge: .top, spacing: 0) {
            Button { store.showProjectSwitcher.toggle() } label: {
                HStack(spacing: 10) {
                    ProjectIcon(project: project, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.name).font(.headline).lineLimit(1)
                        Text(store.snapshot?.branch ?? "Repository").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.tertiary)
                }.padding(14).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, preferences.windowFullScreen ? 0 : 52).help("Switch Project (⌘T or ⌘K)")
                .disabled(store.isBusy || store.isGenerating)
                .popover(isPresented: Binding(get: { store.showProjectSwitcher && store.sidebarVisible }, set: { store.showProjectSwitcher = $0 }), arrowEdge: .trailing) { ProjectSwitcherView() }
                .contextMenu { Button("Customise Project…") { library.editingProject = library.activeProject } }
        }
    }
}

private struct SidebarHeader: View {
    let title: String
    @Environment(Preferences.self) private var preferences
    var body: some View {
        Text(title).font(.system(size: max(11, preferences.layout.interfaceSize - 2), weight: .semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isHeader)
    }
}

/// A sidebar row that fills the sidebar's width, truncating its title only when it truly runs out of
/// room and keeping the trailing accessory (a count or checkmark) pinned to the right edge.
private struct SidebarRow<Trailing: View>: View {
    let title: String
    let symbol: String
    var selected = false
    var truncation: Text.TruncationMode = .tail
    let action: () -> Void
    @ViewBuilder let trailing: () -> Trailing
    @Environment(Preferences.self) private var preferences
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.tint).frame(width: 20)
                Text(title).lineLimit(1).truncationMode(truncation)
                    .frame(maxWidth: .infinity, alignment: .leading)
                trailing().fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: preferences.layout.rowHeight + 4, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.1 : hovering ? 0.05 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct RepositoryStoreKey: FocusedValueKey { typealias Value = RepositoryStore }
extension FocusedValues {
    var repositoryStore: RepositoryStore? {
        get { self[RepositoryStoreKey.self] }
        set { self[RepositoryStoreKey.self] = newValue }
    }
}

struct NewBranchView: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("New Branch").font(.title2.bold())
            Text("Create a branch from \(store.snapshot?.branch ?? "HEAD").").foregroundStyle(.secondary)
            TextField("Branch name", text: $name).textFieldStyle(.roundedBorder)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Create Branch") {
                    Task {
                        busy = true
                        do {
                            try await store.git.createBranch(name.trimmingCharacters(in: .whitespacesAndNewlines))
                            store.selectedCommitID = nil
                            try await store.reload()
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                        busy = false
                    }
                }.keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }.padding(24).frame(width: 420).disabled(busy).interactiveDismissDisabled(busy)
    }
}

/// The Cancel button shown above a progress bar, on the right of its label.
struct OperationCancelButton: View {
    let store: RepositoryStore
    var body: some View {
        if store.interruption != nil {
            Button(store.isCancelling ? "Cancelling…" : "Cancel") { store.cancelOperation() }
                .buttonStyle(.borderless).controlSize(.small)
                .keyboardShortcut(".", modifiers: .command)
                .disabled(store.isCancelling)
                .help("Stop the Git command that’s running (⌘.)")
        }
    }
}

/// An indeterminate bar for operations that can't report a fraction, naming the step that is running.
struct ActivityProgressView: View {
    let store: RepositoryStore
    var body: some View {
        let activity = store.activity
        let detail = store.activityDetail
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if let detail {
                    Text(activity.hasSuffix("…") ? String(activity.dropLast()) : activity)
                    Text(detail).foregroundStyle(.secondary)
                } else {
                    Text(activity)
                }
                Spacer()
                OperationCancelButton(store: store)
            }.font(.caption).lineLimit(1)
            ProgressView().progressViewStyle(.linear)
                .accessibilityLabel(detail ?? activity)
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct PushProgressView: View {
    let store: RepositoryStore
    let progress: GitTransferProgress
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Text(progress.phase)
                if let fraction = progress.fraction {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Spacer()
                if let transferred = progress.transferred { Text(transferred).foregroundStyle(.secondary) }
                if let speed = progress.speed { Text(speed).monospacedDigit().foregroundStyle(.secondary) }
                OperationCancelButton(store: store)
            }.font(.caption).lineLimit(1)
            ProgressView(value: progress.fraction).progressViewStyle(.linear)
                .accessibilityLabel(progress.phase)
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
}
