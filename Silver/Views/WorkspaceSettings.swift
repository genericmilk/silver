import SwiftUI

struct WorkspaceSettings: View {
    @Environment(Preferences.self) private var preferences
    @AppStorage(ExternalApps.editorKey) private var editor = ExternalApps.editor?.bundleID ?? ""
    @AppStorage(ExternalApps.terminalKey) private var terminal = ExternalApps.terminal?.bundleID ?? "com.apple.Terminal"
    @AppStorage(ExternalApps.agentKey) private var agent = CodingAgent.copilot.rawValue
    private let installedEditors = ExternalApps.installed(ExternalApps.editors)
    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section {
                Toggle("Enter full screen when opening a project", isOn: $preferences.layout.fullScreenOnOpen)
                Toggle("Exit full screen when returning to All Projects", isOn: $preferences.layout.exitFullScreenOnLibrary)
            } header: { Text("Window") } footer: {
                Text("Silver remembers the size of the window, the sidebar and every resizable pane. Double-click a divider to reset it.")
            }
            Section("Repository") {
                Picker("Open repositories to", selection: $preferences.layout.defaultSection) {
                    ForEach(RepositorySection.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                Toggle("Show sidebar when opening a repository", isOn: $preferences.layout.sidebarInitiallyVisible)
                Toggle("Show branches in the sidebar", isOn: $preferences.layout.showSidebarBranches)
                Toggle("Show file paths", isOn: $preferences.layout.showFilePaths)
                Toggle("Show file status badges", isOn: $preferences.layout.showFileStatus)
            }
            Section {
                Picker("Commit button", selection: $preferences.layout.commitAction) {
                    Text("Commit").tag("commit")
                    Text("Commit & Push").tag("commitAndPush")
                }.pickerStyle(.segmented)
                Toggle("Offer “\(preferences.layout.commitPushes ? "Commit" : "Commit & Push")” from the button’s menu", isOn: $preferences.layout.showAlternateCommitAction)
                Toggle("Publish branches that aren’t on a remote yet", isOn: $preferences.layout.publishBranchesOnPush)
            } header: { Text("Committing") } footer: {
                Text("⌘↩ runs the commit button and ⇧⌘↩ runs the other action. When publishing is off, Silver asks before pushing a new branch.")
            }
            Section {
                Picker("Editor", selection: $editor) {
                    if installedEditors.isEmpty { Text("None found").tag("") }
                    ForEach(installedEditors) { Text($0.name).tag($0.bundleID) }
                }
                Picker("Terminal", selection: $terminal) {
                    ForEach(ExternalApps.installed(ExternalApps.terminals)) { Text($0.name).tag($0.bundleID) }
                }
                Picker("Coding agent", selection: $agent) {
                    ForEach(CodingAgent.allCases) { Text($0.name).tag($0.rawValue) }
                }
            } header: { Text("Integrations") } footer: {
                Text("Used by the Repository menu’s Open commands. The coding agent starts in your terminal with the `\(ExternalApps.agent.command)` command, so it needs to be installed there.")
            }
            Section("Project Library") {
                Picker("Sort projects by", selection: $preferences.layout.projectSort) {
                    Text("Last Opened").tag("recent")
                    Text("Name").tag("name")
                }
                Toggle("Show project paths", isOn: $preferences.layout.showProjectPaths)
                Toggle("Show when projects were last opened", isOn: $preferences.layout.showProjectDates)
                Toggle("Open projects with a single click", isOn: $preferences.layout.singleClickProjects)
            }
        }.formStyle(.grouped)
    }
}
