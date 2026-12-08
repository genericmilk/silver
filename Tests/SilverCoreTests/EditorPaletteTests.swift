import Foundation
import Testing
@testable import SilverCore

@Test func editorPalettePersistsSeparateLightAndDarkOverrides() throws {
    var palette = EditorPalette()
    let light = EditorColor(red: 0.1, green: 0.2, blue: 0.3)
    let dark = EditorColor(red: 0.8, green: 0.7, blue: 0.6)
    let background = EditorColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 0.24)
    palette[.keyword, dark: false] = light
    palette[.keyword, dark: true] = dark
    palette[.additionBackground, dark: true] = background
    let restored = try JSONDecoder().decode(EditorPalette.self, from: JSONEncoder().encode(palette))
    #expect(restored == palette)
    #expect(restored[.keyword, dark: false] == light)
    #expect(restored[.keyword, dark: true] == dark)
    #expect(restored[.additionBackground, dark: true]?.alpha == 0.24)
    #expect(restored[.text, dark: true] == nil)
}

@Test func resettingPalettePreservesTheOtherAppearance() {
    var palette = EditorPalette()
    let color = EditorColor(red: 0.2, green: 0.4, blue: 0.6)
    for role in EditorColorRole.allCases {
        palette[role, dark: false] = color
        palette[role, dark: true] = color
    }
    palette.reset(dark: true)
    for role in EditorColorRole.allCases {
        #expect(palette[role, dark: true] == nil)
        #expect(palette[role, dark: false] == color)
    }
    palette[.keyword, dark: false] = nil
    #expect(palette[.keyword, dark: false] == nil)
    #expect(palette[.string, dark: false] == color)
}
