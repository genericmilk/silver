import SwiftUI
import UniformTypeIdentifiers

/// Export and import of themes and settings, so people can share how Silver looks.
struct SettingsSharingSection: View {
    @Environment(Preferences.self) private var preferences
    @State private var pending: PendingImport?
    @State private var lastImport: PendingImport?
    @State private var undoData: Data?
    @State private var error: String?

    private struct PendingImport {
        var name: String
        var file: SettingsFile
    }

    var body: some View {
        Section {
            HStack {
                Menu("Export") {
                    Button("Theme…") { export(.theme) }
                    Button("All Settings…") { export(.settings) }
                }.fixedSize()
                Button("Import…", action: chooseImport)
                Spacer()
                if let lastImport, undoData != nil {
                    Text("Imported “\(lastImport.name)”").foregroundStyle(.secondary).lineLimit(1)
                    Button("Undo", action: undoImport)
                }
            }
        } header: { Text("Themes & Sharing") } footer: {
            Text("A theme holds your appearance, accent, fonts, sizes, density and editor colour palettes. All Settings adds diff, workspace and commit-writing preferences. API keys and the apps installed on your Mac are never included.")
        }
        .confirmationDialog(pending.map { "Import “\($0.name)”?" } ?? "", isPresented: Binding { pending != nil } set: { if !$0 { pending = nil } }, presenting: pending) { item in
            Button("Import") { apply(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.file.resolvedKind == .theme
                 ? "This replaces your current appearance, fonts and colour palettes."
                 : "This replaces the settings it contains, including appearance, editor, workspace and commit-writing preferences.")
        }
        .alert("Couldn’t Import or Export", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func export(_ kind: SettingsFile.Kind) {
        let data: Data
        do { data = try preferences.exportSettings(kind) } catch { self.error = error.localizedDescription; return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = kind == .theme ? "Silver Theme.json" : "Silver Settings.json"
        panel.message = kind == .theme ? "Save your appearance, fonts and colours to share." : "Save all of your Silver settings."
        Task {
            guard await present(panel) == .OK, let url = panel.url else { return }
            do { try data.write(to: url, options: .atomic) } catch { self.error = error.localizedDescription }
        }
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Silver theme or settings file."
        Task {
            guard await present(panel) == .OK, let url = panel.url else { return }
            do {
                let file = try Preferences.readSettings(Data(contentsOf: url))
                pending = PendingImport(name: url.deletingPathExtension().lastPathComponent, file: file)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func apply(_ item: PendingImport) {
        let previous = try? preferences.exportSettings(.settings)
        do {
            try preferences.importSettings(item.file)
            undoData = previous
            lastImport = item
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func undoImport() {
        guard let undoData, let file = try? Preferences.readSettings(undoData) else { return }
        try? preferences.importSettings(file)
        self.undoData = nil
        lastImport = nil
    }

    private func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        if let window = NSApp.keyWindow { return await panel.beginSheetModal(for: window) }
        return panel.runModal()
    }
}
