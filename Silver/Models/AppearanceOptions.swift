import SwiftUI

struct AppearanceOptions: Codable, Equatable {
    var interfaceFont = "system"
    var interfaceSize = 13.0
    var density = "standard"
    var codeFont = "SF Mono"
    var codeSize = 12.0
    var codeLineSpacing = 2.0
    var wrapLines = false
    var diffBackgrounds = true
    var diffPalette = "classic"
    var contextLines = 3
    var expandContext = false
    var showSidebarBranches = true
    var showFilePaths = true
    var showFileStatus = true
    var showProjectPaths = true
    var showProjectDates = true
    var projectSort = "recent"
    var singleClickProjects = false
    var defaultSection = "Changes"
    var sidebarInitiallyVisible = true
    var useProjectAccent = false
    var commitEditorHeight = 80.0
    var animateIcons = true
    var interfaceAnimations = true
    var fullScreenOnOpen = false
    /// Leaving a project for the project library takes the window out of full screen.
    var exitFullScreenOnLibrary = false
    /// What the commit button does: "commit" or "commitAndPush".
    var commitAction = "commit"
    /// Shows the other commit action in a menu beside the commit button.
    var showAlternateCommitAction = true
    /// Pushing a branch without an upstream publishes it instead of asking first.
    var publishBranchesOnPush = true

    /// Decodes saved options, filling any keys added since they were saved with defaults
    /// so a new setting never resets the rest of the user's choices.
    static func decode(_ data: Data) -> AppearanceOptions? {
        guard let stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let defaultsData = try? JSONEncoder().encode(AppearanceOptions()),
              let defaults = (try? JSONSerialization.jsonObject(with: defaultsData)) as? [String: Any],
              let merged = try? JSONSerialization.data(withJSONObject: defaults.merging(stored) { _, saved in saved }) else { return nil }
        return try? JSONDecoder().decode(AppearanceOptions.self, from: merged)
    }

    var commitPushes: Bool { commitAction == "commitAndPush" }

    var fontDesign: Font.Design {
        switch interfaceFont { case "rounded": .rounded; case "serif": .serif; case "monospaced": .monospaced; default: .default }
    }
    var rowPadding: CGFloat { density == "compact" ? 2 : density == "relaxed" ? 10 : 5 }
    var rowHeight: CGFloat { density == "compact" ? 22 : density == "relaxed" ? 36 : 28 }
    var codeNSFont: NSFont {
        codeFont == "SF Mono" ? .monospacedSystemFont(ofSize: codeSize, weight: .regular) : NSFont(name: codeFont, size: codeSize) ?? .monospacedSystemFont(ofSize: codeSize, weight: .regular)
    }
    var additionColor: NSColor {
        switch diffPalette { case "accessible": .systemTeal; case "subtle": .labelColor; default: .systemGreen }
    }
    var deletionColor: NSColor {
        switch diffPalette { case "accessible": .systemPink; case "subtle": .secondaryLabelColor; default: .systemRed }
    }
}
