import SwiftUI

extension EditorColor {
    init(_ color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        self.init(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: rgb.alphaComponent)
    }

    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
}

extension EditorColorRole: Identifiable {
    public var id: String { rawValue }
    var name: String {
        switch self {
        case .text: "Code text"
        case .background: "Editor background"
        case .secondaryText: "Notes"
        case .lineNumbers: "Line numbers"
        case .gutterBackground: "Gutter background"
        case .separator: "Separators"
        case .fold: "Unchanged line controls"
        case .fileBackground: "File heading background"
        case .addition: "Added markers & numbers"
        case .deletion: "Removed markers & numbers"
        case .additionText: "Added text"
        case .deletionText: "Removed text"
        case .additionBackground: "Added background"
        case .deletionBackground: "Removed background"
        case .keyword: "Keywords"
        case .string: "Strings"
        case .comment: "Comments"
        case .number: "Numbers"
        case .type: "Types & tags"
        case .function: "Functions"
        case .variable: "Variables & attributes"
        }
    }

    var isLineBackground: Bool { self == .additionBackground || self == .deletionBackground }

    init(syntax: SyntaxKind) {
        switch syntax {
        case .keyword: self = .keyword
        case .string: self = .string
        case .comment: self = .comment
        case .number: self = .number
        case .type: self = .type
        case .function: self = .function
        case .variable: self = .variable
        }
    }
}

extension AppearanceOptions {
    func editorColor(_ role: EditorColorRole, dark: Bool) -> NSColor {
        if let override = editorPalette[role, dark: dark] { return override.nsColor }
        let color = defaultEditorColor(role, dark: dark)
        var resolved = color
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
    }

    private func defaultEditorColor(_ role: EditorColorRole, dark: Bool) -> NSColor {
        switch role {
        case .text, .additionText, .deletionText: return .labelColor
        case .background: return .textBackgroundColor
        case .secondaryText: return .secondaryLabelColor
        case .lineNumbers: return .tertiaryLabelColor
        case .gutterBackground, .fileBackground: return .controlBackgroundColor
        case .separator: return .separatorColor.withAlphaComponent(0.35)
        case .fold: return .linkColor
        case .addition:
            switch diffPalette { case "accessible": return .systemTeal; case "subtle": return .labelColor; default: return .systemGreen }
        case .deletion:
            switch diffPalette { case "accessible": return .systemPink; case "subtle": return .secondaryLabelColor; default: return .systemRed }
        case .additionBackground: return editorColor(.addition, dark: dark).withAlphaComponent(0.08)
        case .deletionBackground: return editorColor(.deletion, dark: dark).withAlphaComponent(0.08)
        default: break
        }
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch (role, dark) {
        case (.keyword, true): rgb = (0.78, 0.52, 0.92)
        case (.string, true): rgb = (0.94, 0.56, 0.52)
        case (.comment, true): rgb = (0.55, 0.61, 0.56)
        case (.number, true): rgb = (0.87, 0.72, 0.49)
        case (.type, true): rgb = (0.49, 0.78, 0.78)
        case (.function, true): rgb = (0.49, 0.68, 0.91)
        case (.variable, true): rgb = (0.78, 0.68, 0.54)
        case (.keyword, false): rgb = (0.57, 0.18, 0.65)
        case (.string, false): rgb = (0.67, 0.19, 0.20)
        case (.comment, false): rgb = (0.37, 0.43, 0.38)
        case (.number, false): rgb = (0.54, 0.35, 0.16)
        case (.type, false): rgb = (0.14, 0.40, 0.46)
        case (.function, false): rgb = (0.16, 0.34, 0.65)
        case (.variable, false): rgb = (0.51, 0.36, 0.23)
        default: return .labelColor
        }
        return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    mutating func applyDiffPreset(_ preset: String, dark: Bool) {
        var defaults = AppearanceOptions()
        defaults.diffPalette = preset
        for role: EditorColorRole in [.addition, .deletion, .additionText, .deletionText, .additionBackground, .deletionBackground] {
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                editorPalette[role, dark: dark] = EditorColor(defaults.editorColor(role, dark: dark))
            }
        }
    }
}
