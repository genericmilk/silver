import SwiftUI

struct ProjectSwitcherView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var highlighted: UUID?
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?
    private var matchingProjects: [Project] {
        library.sortedProjects.filter { project in
            search.isEmpty || project.name.localizedCaseInsensitiveContains(search)
                || project.path.localizedCaseInsensitiveContains(search)
                || library.groups.contains { $0.id == project.groupID && $0.name.localizedCaseInsensitiveContains(search) }
        }
    }
    private var ungrouped: [Project] {
        matchingProjects.filter { project in !library.groups.contains { $0.id == project.groupID } }
    }
    private var groups: [ProjectGroup] {
        library.groups.filter { group in matchingProjects.contains { $0.groupID == group.id } }
    }
    // Keep keyboard navigation in the same order as the displayed sections.
    private var results: [Project] {
        ungrouped + groups.flatMap { group in matchingProjects.filter { $0.groupID == group.id } }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a project", text: $search).textFieldStyle(.plain)
                    .focused($searchFocused)
            }.padding(14)
            Divider()
            if results.isEmpty {
                ContentUnavailableView.search(text: search).frame(height: 180)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $highlighted) {
                        ForEach(ungrouped) { project in projectRow(project) }
                        ForEach(groups) { group in
                            Section {
                                ForEach(matchingProjects.filter { $0.groupID == group.id }) { project in
                                    projectRow(project)
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    ProjectGroupIcon(group: group, size: 16)
                                    Text(group.name).lineLimit(1)
                                }
                            }
                        }
                    }.listStyle(.inset)
                        .onChange(of: highlighted) { _, id in
                            if let id { proxy.scrollTo(id) }
                        }
                }.frame(height: min(280, CGFloat(results.count) * 56 + CGFloat(groups.count) * 30 + 14))
            }
            Divider()
            HStack {
                Button("All Projects") { dismiss(); library.closeProject() }
                Spacer()
                Button("Open Repository…") { dismiss(); library.chooseRepository() }
            }.buttonStyle(.borderless).font(.callout).padding(12)
        }
        .frame(width: 380)
        .onAppear {
            searchFocused = true
            highlighted = results.first?.id
            installKeyMonitor()
        }
        .onDisappear { removeKeyMonitor() }
        .task { await library.refreshChangeCounts() }
        .onChange(of: search) { highlighted = results.first?.id }
    }

    // The search field's editor swallows arrow keys before SwiftUI's key handlers see them, so watch
    // key presses directly while the switcher is open.
    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers.isEmpty else { return event }
            // Let an input method finish composing before Return opens anything.
            if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return event }
            switch event.keyCode {
            case 125: move(1); return nil          // down arrow
            case 126: move(-1); return nil         // up arrow
            case 36, 76: openHighlighted(); return nil // return, keypad enter
            case 53: dismiss(); return nil         // escape
            default: return event
            }
        }
    }
    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
    private func projectRow(_ project: Project) -> some View {
        HStack(spacing: 10) {
            ProjectIcon(project: project, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(project.name).fontWeight(.medium).lineLimit(1)
                Text(project.displayPath).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            ChangeCountBadge(count: library.changeCounts[project.id])
            Image(systemName: "checkmark").font(.caption).foregroundStyle(.secondary)
                .opacity(project.id == library.activeProject?.id ? 1 : 0).accessibilityHidden(project.id != library.activeProject?.id)
        }.padding(.vertical, 4).tag(project.id).id(project.id).contentShape(Rectangle())
            .onTapGesture { open(project) }
    }

    private func move(_ offset: Int) {
        guard !results.isEmpty else { return }
        guard let index = results.firstIndex(where: { $0.id == highlighted }) else { highlighted = results.first?.id; return }
        highlighted = results[min(max(0, index + offset), results.count - 1)].id
    }
    private func openHighlighted() {
        if let project = results.first(where: { $0.id == highlighted }) ?? results.first { open(project) }
    }
    private func open(_ project: Project) {
        dismiss()
        if library.activeProject?.id != project.id { Task { await library.open(project.url) } }
    }
}

/// A small capsule showing how many files in a project have uncommitted changes. Hidden when there are none.
struct ChangeCountBadge: View {
    let count: Int?
    var body: some View {
        if let count, count > 0 {
            Text(count > 999 ? "999+" : "\(count)")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
                .fixedSize()
                .help("\(count) pending \(count == 1 ? "change" : "changes")")
                .accessibilityLabel("\(count) pending \(count == 1 ? "change" : "changes")")
                .transition(.opacity)
        }
    }
}
