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

    /// Reads `#RRGGBB` or `#RRGGBBAA`.
    public init?(hex: String) {
        var digits = hex.trimmingCharacters(in: .whitespaces)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6 || digits.count == 8, let value = UInt32(digits, radix: 16) else { return nil }
        let rgba = digits.count == 6 ? value << 8 | 0xFF : value
        self.init(red: Double(rgba >> 24 & 0xFF) / 255, green: Double(rgba >> 16 & 0xFF) / 255,
                  blue: Double(rgba >> 8 & 0xFF) / 255, alpha: Double(rgba & 0xFF) / 255)
    }

    private enum CodingKeys: String, CodingKey { case red, green, blue, alpha }

    /// Accepts the stored component form (alpha optional) or a hex string, so themes can be written by hand.
    public init(from decoder: Decoder) throws {
        if let hex = try? decoder.singleValueContainer().decode(String.self) {
            guard let color = EditorColor(hex: hex) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "“\(hex)” isn’t a #RRGGBB or #RRGGBBAA colour"))
            }
            self = color
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        red = try values.decode(Double.self, forKey: .red)
        green = try values.decode(Double.self, forKey: .green)
        blue = try values.decode(Double.self, forKey: .blue)
        alpha = try values.decodeIfPresent(Double.self, forKey: .alpha) ?? 1
    }
}

/// Stores only overrides, so untouched colours continue to follow system defaults.
public struct EditorPalette: Codable, Equatable, Sendable {
    private var light: [String: EditorColor] = [:]
    private var dark: [String: EditorColor] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case light, dark }

    /// Either appearance may be left out, so hand-written or partial themes still load.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        light = try values.decodeIfPresent([String: EditorColor].self, forKey: .light) ?? [:]
        dark = try values.decodeIfPresent([String: EditorColor].self, forKey: .dark) ?? [:]
    }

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
