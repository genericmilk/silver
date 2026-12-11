import SwiftUI
import UniformTypeIdentifiers

/// A shareable Silver settings file. Every field is optional so a file can carry
/// just a theme, or a hand-written subset, and anything it leaves out stays as it is.
struct SettingsFile: Codable {
    enum Kind: String, Codable {
        /// Appearance, fonts and colours.
        case theme
        /// Everything in Settings except API keys and the apps installed on this Mac.
        case settings
    }

    static let format = "silver-settings"
    static let version = 1

    var format: String? = SettingsFile.format
    var version: Int? = SettingsFile.version
    var kind: Kind? = nil
    var appearance: String?
    var accent: String?
    var diffStyle: String?
    var lineNumbers: Bool?
    var provider: String?
    var models: [String: String]?
    var commitInstruction: String?
    /// A full or partial set of `AppearanceOptions` keys.
    var options: JSONValue?

    /// The `AppearanceOptions` keys a theme carries: how Silver looks, not how it behaves.
    static let themeOptionKeys: Set<String> = [
        "interfaceFont", "interfaceSize", "density",
        "codeFont", "codeSize", "codeLineSpacing",
        "diffBackgrounds", "diffPalette", "editorPalette",
        "syntaxHighlighting", "syntaxOnChangedLines", "useProjectAccent",
    ]

    var resolvedKind: Kind { kind ?? .settings }

    /// True when the file holds nothing Silver recognises, such as some other app's JSON.
    var isEmpty: Bool {
        appearance == nil && accent == nil && diffStyle == nil && lineNumbers == nil && provider == nil
            && models == nil && commitInstruction == nil && (options?.objectValue?.isEmpty ?? true)
    }
}

enum SettingsTransferError: LocalizedError {
    case unreadable(String)
    case notSilverSettings
    case newerVersion(Int)
    case invalidOptions(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let reason): "The file couldn’t be read. \(reason)"
        case .notSilverSettings: "This file isn’t a Silver theme or settings file."
        case .newerVersion(let version): "This file was made by a newer version of Silver (format \(version)). Update Silver to import it."
        case .invalidOptions(let reason): "Some settings in this file aren’t valid. \(reason)"
        }
    }
}

extension Preferences {
    func exportSettings(_ kind: SettingsFile.Kind) throws -> Data {
        let options = try JSONValue(encoding: layout)
        var file = SettingsFile(kind: kind)
        file.appearance = appearance
        file.accent = accent.rawValue
        switch kind {
        case .theme:
            file.options = options.filtered(to: SettingsFile.themeOptionKeys)
        case .settings:
            file.options = options
            file.diffStyle = diffStyle
            file.lineNumbers = lineNumbers
            file.provider = provider.rawValue
            file.models = models
            file.commitInstruction = instruction
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(file)
    }

    static func readSettings(_ data: Data) throws -> SettingsFile {
        let file: SettingsFile
        do { file = try JSONDecoder().decode(SettingsFile.self, from: data) }
        catch { throw SettingsTransferError.unreadable(Self.describe(error)) }
        guard file.format == nil || file.format == SettingsFile.format else { throw SettingsTransferError.notSilverSettings }
        if let version = file.version, version > SettingsFile.version { throw SettingsTransferError.newerVersion(version) }
        if let options = file.options, options.objectValue == nil { throw SettingsTransferError.invalidOptions("“options” must be an object.") }
        guard !file.isEmpty else { throw SettingsTransferError.notSilverSettings }
        return file
    }

    /// Applies everything the file contains. Nothing changes unless the whole file is valid.
    func importSettings(_ file: SettingsFile) throws {
        var newLayout = layout
        if let options = file.options {
            do { newLayout = try JSONValue(encoding: layout).merging(options).decode(AppearanceOptions.self) }
            catch { throw SettingsTransferError.invalidOptions(Self.describe(error)) }
        }
        if let value = file.appearance, ["system", "light", "dark"].contains(value) { appearance = value }
        if let value = file.accent.flatMap(ProjectColor.init(rawValue:)) { accent = value }
        if let value = file.diffStyle, ["inline", "split"].contains(value) { diffStyle = value }
        if let value = file.lineNumbers { lineNumbers = value }
        if let value = file.provider.flatMap(AIProvider.init(rawValue:)) { provider = value }
        if let value = file.models { models.merge(value) { _, new in new } }
        if let value = file.commitInstruction { instruction = value }
        if newLayout != layout { layout = newLayout }
    }

    private static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        let path: (DecodingError.Context) -> String = { context in
            let keys = context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
            return keys.isEmpty ? "" : " (at “\(keys)”)"
        }
        switch error {
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            return "A value has the wrong type\(path(context))."
        case .keyNotFound(let key, let context):
            return "“\(key.stringValue)” is missing\(path(context))."
        case .dataCorrupted(let context):
            return context.debugDescription.isEmpty || context.codingPath.isEmpty ? "It isn’t valid JSON." : context.debugDescription + path(context) + "."
        @unknown default:
            return error.localizedDescription
        }
    }
}
