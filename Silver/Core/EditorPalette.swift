import Foundation

public enum EditorColorRole: String, CaseIterable, Sendable {
    case text, background, secondaryText, lineNumbers, gutterBackground, separator, fold, fileBackground
    case addition, deletion, additionText, deletionText, additionBackground, deletionBackground
    case keyword, string, comment, number, type, function, variable
}

public struct EditorColor: Codable, Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
}

/// Stores only overrides, so untouched colours continue to follow system defaults.
public struct EditorPalette: Codable, Equatable, Sendable {
    private var light: [String: EditorColor] = [:]
    private var dark: [String: EditorColor] = [:]

    public init() {}

    public subscript(_ role: EditorColorRole, dark isDark: Bool) -> EditorColor? {
        get { (isDark ? dark : light)[role.rawValue] }
        set {
            if isDark { dark[role.rawValue] = newValue }
            else { light[role.rawValue] = newValue }
        }
    }

    public mutating func reset(dark isDark: Bool) {
        if isDark { dark.removeAll() } else { light.removeAll() }
    }
}
