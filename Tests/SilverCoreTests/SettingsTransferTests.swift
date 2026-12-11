import Foundation
import Testing
@testable import SilverCore

private struct Sample: Codable, Equatable {
    var font = "SF Mono"
    var size = 12.0
    var lines = 3
    var wrap = false
    var palette = EditorPalette()
}

@Test func jsonValueRoundTripsSettingsStructs() throws {
    var sample = Sample()
    sample.palette[.keyword, dark: true] = EditorColor(red: 0.5, green: 0.25, blue: 1, alpha: 0.5)
    let value = try JSONValue(encoding: sample)
    #expect(try value.decode(Sample.self) == sample)
}

@Test func themeSubsetMergesOverExistingSettings() throws {
    var current = Sample()
    current.wrap = true
    let theme = try JSONValue(encoding: Sample(font: "Menlo", size: 15, lines: 10, wrap: false))
        .filtered(to: ["font", "size"])
    #expect(theme.objectValue?.keys.sorted() == ["font", "size"])
    let merged = try JSONValue(encoding: current).merging(theme).decode(Sample.self)
    #expect(merged.font == "Menlo")
    #expect(merged.size == 15)
    #expect(merged.lines == 3)
    #expect(merged.wrap == true)
}

@Test func handWrittenPalettesAcceptHexAndPartialAppearances() throws {
    let json = ##"{"dark": {"keyword": "#FF8000", "additionBackground": "#00FF0033", "string": {"red": 1, "green": 0, "blue": 0}}}"##
    let palette = try JSONDecoder().decode(EditorPalette.self, from: Data(json.utf8))
    #expect(palette[.keyword, dark: true] == EditorColor(red: 1, green: 128.0 / 255, blue: 0))
    #expect(palette[.additionBackground, dark: true]?.alpha == 0x33 / 255.0)
    #expect(palette[.string, dark: true] == EditorColor(red: 1, green: 0, blue: 0, alpha: 1))
    #expect(palette[.keyword, dark: false] == nil)
}

@Test func invalidHexColoursAreRejected() {
    #expect(EditorColor(hex: "#12345") == nil)
    #expect(EditorColor(hex: "zzzzzz") == nil)
    #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(EditorPalette.self, from: Data(#"{"light": {"text": "blue"}}"#.utf8))
    }
}
