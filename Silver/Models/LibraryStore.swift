import SwiftUI

@MainActor @Observable
final class LibraryStore {
    var projects: [Project] = []
    var groups: [ProjectGroup] = []
    var activeProject: Project?
    var error: String?
    var isOpening = false
    var showClone = false
    var showOpenPanel = false
    var editingProject: Project?
    var pendingProject: Project?
    var clonedRepository: URL?
    /// Pending change counts per project, refreshed whenever a project list is shown.
    var changeCounts: [UUID: Int] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: "projectGroups"),
           let groups = try? JSONDecoder().decode([ProjectGroup].self, from: data) {
            self.groups = groups
        }
        if let data = UserDefaults.standard.data(forKey: "projects"), let projects = try? JSONDecoder().decode([Project].self, from: data) {
            self.projects = projects
        }
    }

    var sortedProjects: [Project] {
        projects.sorted { a, b in a.pinned != b.pinned ? a.pinned : a.lastOpened > b.lastOpened }
    }

    func refreshChangeCounts() async {
        let targets = projects.map { ($0.id, $0.url) }
        let counts = await withTaskGroup(of: (UUID, Int?).self) { group in
            for (id, url) in targets {
                group.addTask {
                    guard FileManager.default.fileExists(atPath: url.path) else { return (id, nil) }
                    return (id, try? await GitRepository(url: url).changeCount())
                }
            }
            var counts: [UUID: Int] = [:]
            for await (id, count) in group { if let count { counts[id] = count } }
            return counts
        }
        changeCounts = counts
    }

    func save() {
        if let data = try? JSONEncoder().encode(groups) { UserDefaults.standard.set(data, forKey: "projectGroups") }
        if let data = try? JSONEncoder().encode(projects) { UserDefaults.standard.set(data, forKey: "projects") }
    }

    func update(_ project: Project) {
        if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i] = project }
        if activeProject?.id == project.id { activeProject = project }
        save()
    }

    func remove(_ project: Project) { projects.removeAll { $0.id == project.id }; save() }

    /// The project Repository › Remove… is asking about.
    var pendingRemoval: Project?

    /// Removes a project from Silver, closing it if it's open. The folder can go to the Trash too.
    func remove(_ project: Project, movingToTrash: Bool) {
        if activeProject?.id == project.id { closeProject() }
        remove(project)
        guard movingToTrash else { return }
        do { try FileManager.default.trashItem(at: project.url, resultingItemURL: nil) }
        catch { self.error = error.localizedDescription }
    }

    func saveGroup(_ value: ProjectGroup) {
        var group = value
        group.name = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !group.name.isEmpty else { return }
        if let index = groups.firstIndex(where: { $0.id == group.id }) {
            groups[index] = group
        } else {
            groups.append(group)
        }
        save()
    }

    func toggleGroup(_ group: ProjectGroup) {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[index].isExpanded.toggle()
        save()
    }

    func removeGroup(_ group: ProjectGroup) {
        groups.removeAll { $0.id == group.id }
        for index in projects.indices where projects[index].groupID == group.id {
            projects[index].groupID = nil
        }
        if activeProject?.groupID == group.id { activeProject?.groupID = nil }
        save()
    }

    func move(_ project: Project, to group: ProjectGroup?) {
        var project = project
        project.groupID = group?.id
        update(project)
    }

    func open(_ url: URL) async {
        guard !isOpening else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            let root = try await GitRepository(url: url).root()
            if let project = projects.first(where: { $0.path == root.path }) { activate(project) }
            else { pendingProject = Project(path: root.path, name: root.lastPathComponent) }
        } catch { self.error = error.localizedDescription }
    }

    func add(_ project: Project) {
        guard !projects.contains(where: { $0.path == project.path }) else { return }
        projects.append(project)
        pendingProject = nil
        activate(project)
    }
    private func activate(_ value: Project) {
        var project = value
        project.lastOpened = Date()
        update(project)
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.3)) { activeProject = project }
        NSDocumentController.shared.noteNewRecentDocumentURL(project.url)
    }

    func closeProject() {
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.3)) { activeProject = nil }
    }

    func chooseRepository() {
        showOpenPanel = true
    }

    func createRepository() {
        let panel = NSSavePanel()
        panel.title = "New Repository"
        panel.nameFieldStringValue = "Untitled"
        panel.prompt = "Create"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    try await GitRepository.initialize(at: url)
                    await self.open(url)
                } catch { self.error = error.localizedDescription }
            }
        }
    }
}
