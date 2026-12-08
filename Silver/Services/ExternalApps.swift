import AppKit
import UniformTypeIdentifiers

struct ExternalApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    var id: String { bundleID }
    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
}

/// A command-line coding agent Silver can start in the repository from the terminal.
enum CodingAgent: String, CaseIterable, Identifiable {
    case copilot, claude, codex, gemini
    var id: String { rawValue }
    var name: String {
        switch self {
        case .copilot: "GitHub Copilot"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        }
    }
    var command: String {
        switch self {
        case .copilot: "copilot"
        case .claude: "claude"
        case .codex: "codex"
        case .gemini: "gemini"
        }
    }
}

@MainActor
enum ExternalApps {
    static let editorKey = "externalEditor"
    static let terminalKey = "terminalApp"
    static let agentKey = "codingAgent"

    static let editors = [
        ExternalApp(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code"),
        ExternalApp(bundleID: "com.microsoft.VSCodeInsiders", name: "Visual Studio Code Insiders"),
        ExternalApp(bundleID: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        ExternalApp(bundleID: "com.exafunction.windsurf", name: "Windsurf"),
        ExternalApp(bundleID: "dev.zed.Zed", name: "Zed"),
        ExternalApp(bundleID: "com.apple.dt.Xcode", name: "Xcode"),
        ExternalApp(bundleID: "com.sublimetext.4", name: "Sublime Text"),
        ExternalApp(bundleID: "com.panic.Nova", name: "Nova"),
        ExternalApp(bundleID: "com.barebones.bbedit", name: "BBEdit"),
        ExternalApp(bundleID: "com.jetbrains.intellij", name: "IntelliJ IDEA"),
        ExternalApp(bundleID: "com.jetbrains.WebStorm", name: "WebStorm"),
        ExternalApp(bundleID: "com.google.android.studio", name: "Android Studio"),
    ]
    static let terminals = [
        ExternalApp(bundleID: "com.apple.Terminal", name: "Terminal"),
        ExternalApp(bundleID: "com.googlecode.iterm2", name: "iTerm"),
        ExternalApp(bundleID: "com.mitchellh.ghostty", name: "Ghostty"),
        ExternalApp(bundleID: "dev.warp.Warp-Stable", name: "Warp"),
        ExternalApp(bundleID: "com.github.wez.wezterm", name: "WezTerm"),
        ExternalApp(bundleID: "net.kovidgoyal.kitty", name: "kitty"),
    ]

    static func installed(_ apps: [ExternalApp]) -> [ExternalApp] { apps.filter { $0.url != nil } }

    /// The saved choice when it's still installed, otherwise the first installed app in the list.
    static func preferred(_ apps: [ExternalApp], key: String) -> ExternalApp? {
        let available = installed(apps)
        let saved = UserDefaults.standard.string(forKey: key)
        return available.first { $0.bundleID == saved } ?? available.first
    }

    static var editor: ExternalApp? { preferred(editors, key: editorKey) }
    static var terminal: ExternalApp? { preferred(terminals, key: terminalKey) }
    static var agent: CodingAgent { CodingAgent(rawValue: UserDefaults.standard.string(forKey: agentKey) ?? "") ?? .copilot }

    static func open(_ folder: URL, with app: ExternalApp) async throws {
        guard let appURL = app.url else { throw GitFailure("\(app.name) isn’t installed.") }
        try await open(folder, withApplicationAt: appURL)
    }

    static func open(_ folder: URL, withApplicationAt appURL: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([folder], withApplicationAt: appURL, configuration: configuration)
    }

    /// Opens the folder with an app the user picks, like Finder's Open With menu.
    static func chooseApplication() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Open With"
        panel.prompt = "Open"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Runs a command in a new terminal window at the folder, leaving an interactive shell behind it.
    /// A .command file avoids needing permission to script the terminal.
    static func run(_ command: String, in folder: URL, terminal: ExternalApp) async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("Silver-\(UUID().uuidString).command")
        let text = """
        #!/bin/zsh
        rm -f -- "$0"
        cd -- \(shellQuote(folder.path)) || exit 1
        exec "${SHELL:-/bin/zsh}" -ilc \(shellQuote(command + "; exec \"${SHELL:-/bin/zsh}\" -il"))

        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        guard let appURL = terminal.url else { throw GitFailure("\(terminal.name) isn’t installed.") }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.open([script], withApplicationAt: appURL, configuration: configuration)
    }

    private static func shellQuote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
