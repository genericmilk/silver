import SwiftUI

struct EditorSettings: View {
    @Environment(Preferences.self) private var preferences
    @Environment(\.colorScheme) private var scheme
    @State private var paletteDark = false
    @State private var sample = PaletteSample.swift
    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section("Code") {
                Picker("Font", selection: $preferences.layout.codeFont) {
                    ForEach(["SF Mono", "Menlo", "Monaco", "Courier"], id: \.self) { Text($0).tag($0) }
                }
                Stepper("Font size: \(Int(preferences.layout.codeSize)) pt", value: $preferences.layout.codeSize, in: 10...22, step: 1)
                Stepper("Line spacing: \(Int(preferences.layout.codeLineSpacing)) pt", value: $preferences.layout.codeLineSpacing, in: 0...8, step: 1)
                Toggle("Wrap long lines", isOn: $preferences.layout.wrapLines)
                Toggle("Syntax highlighting", isOn: $preferences.layout.syntaxHighlighting)
                Toggle("Syntax colours on changed lines", isOn: $preferences.layout.syntaxOnChangedLines)
                    .disabled(!preferences.layout.syntaxHighlighting)
            }
            Section("Diffs") {
                Picker("Layout", selection: $preferences.diffStyle) {
                    Text("Inline").tag("inline")
                    Text("Side by Side").tag("split")
                }
                Toggle("Show line numbers", isOn: $preferences.lineNumbers)
                Toggle("Highlight changed line backgrounds", isOn: $preferences.layout.diffBackgrounds)
                Picker("Context around changes", selection: $preferences.layout.contextLines) {
                    ForEach([0, 3, 5, 10], id: \.self) { Text("\($0) lines").tag($0) }
                }
                Toggle("Expand unchanged context by default", isOn: $preferences.layout.expandContext)
            }
            Section("Colour Palette") {
                Picker("Edit palette", selection: $paletteDark) {
                    Text("Light").tag(false)
                    Text("Dark").tag(true)
                }.pickerStyle(.segmented)
                Picker("Sample", selection: $sample) {
                    ForEach(PaletteSample.allCases) { Text($0.rawValue).tag($0) }
                }
                DiffView(text: sample.patch)
                    .environment(\.colorScheme, paletteDark ? .dark : .light)
                    .frame(height: 170)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: resolvedColor(.separator).nsColor), lineWidth: 1))
                HStack {
                    Menu("Diff Presets") {
                        Button("Green & Red") { preferences.layout.applyDiffPreset("classic", dark: paletteDark) }
                        Button("Teal & Pink") { preferences.layout.applyDiffPreset("accessible", dark: paletteDark) }
                        Button("Monochrome") { preferences.layout.applyDiffPreset("subtle", dark: paletteDark) }
                    }
                    Spacer()
                    Button("Reset \(paletteDark ? "Dark" : "Light") Palette") {
                        preferences.layout.editorPalette.reset(dark: paletteDark)
                    }
                }
                DisclosureGroup("Editor & Gutter") {
                    colorControls([.text, .background, .lineNumbers, .gutterBackground, .separator, .fold, .secondaryText, .fileBackground])
                }
                DisclosureGroup("Added & Removed Lines") {
                    colorControls([.addition, .additionText, .additionBackground])
                    opacityControl(.additionBackground, title: "Added background strength")
                    colorControls([.deletion, .deletionText, .deletionBackground])
                    opacityControl(.deletionBackground, title: "Removed background strength")
                }
                DisclosureGroup("Syntax Colours") {
                    colorControls([.keyword, .string, .comment, .number, .type, .function, .variable])
                }
            }
            Section("Commit Editor") {
                Stepper("Description height: \(Int(preferences.layout.commitEditorHeight)) pt", value: $preferences.layout.commitEditorHeight, in: 60...300, step: 20)
            }
        }.formStyle(.grouped)
            .onAppear { paletteDark = scheme == .dark }
    }

    private func resolvedColor(_ role: EditorColorRole) -> EditorColor {
        var result = EditorColor(red: 0, green: 0, blue: 0)
        NSAppearance(named: paletteDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            result = EditorColor(preferences.layout.editorColor(role, dark: paletteDark))
        }
        return result
    }

    private func colorBinding(_ role: EditorColorRole) -> Binding<Color> {
        Binding {
            Color(nsColor: resolvedColor(role).nsColor)
        } set: { color in
            var value = EditorColor(NSColor(color))
            if role.isLineBackground { value.alpha = resolvedColor(role).alpha }
            preferences.layout.editorPalette[role, dark: paletteDark] = value
        }
    }

    private func colorControls(_ roles: [EditorColorRole]) -> some View {
        ForEach(roles) { role in
            ColorPicker(role.name, selection: colorBinding(role), supportsOpacity: !role.isLineBackground)
                .contextMenu {
                    Button("Use Default Colour") { preferences.layout.editorPalette[role, dark: paletteDark] = nil }
                }
        }
    }

    private func opacityControl(_ role: EditorColorRole, title: String) -> some View {
        let opacity = Binding<Double> {
            resolvedColor(role).alpha
        } set: { alpha in
            var value = resolvedColor(role)
            value.alpha = alpha
            preferences.layout.editorPalette[role, dark: paletteDark] = value
        }
        return LabeledContent(title) {
            Slider(value: opacity, in: 0...1).frame(maxWidth: 150).accessibilityLabel(title)
            Text(opacity.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(width: 40, alignment: .trailing)
        }
    }
}

private enum PaletteSample: String, CaseIterable, Identifiable {
    case swift = "Swift", javascript = "JavaScript", python = "Python", php = "PHP"
    case html = "HTML", css = "CSS", sql = "SQL", json = "JSON"
    var id: String { rawValue }

    var patch: String {
        let file: String
        let body: String
        switch self {
        case .swift:
            file = "Greeting.swift"
            body = " // Greeting\n-let greeting = \"Hello\"\n+let greeting = \"Silver\"\n print(greeting)"
        case .javascript:
            file = "greeting.js"
            body = " // Greeting\n-const greeting = \"Hello\";\n+const greeting = \"Silver\";\n console.log(greeting);"
        case .python:
            file = "greeting.py"
            body = " # Greeting\n-def greet(name=\"Hello\"):\n+def greet(name=\"Silver\"):\n     return name"
        case .php:
            file = "Greeting.php"
            body = " <?php\n-$greeting = \"Hello\";\n+$greeting = \"Silver\";\n echo $greeting;"
        case .html:
            file = "index.html"
            body = " <!-- Greeting -->\n-<h1 class=\"title\">Hello</h1>\n+<h1 class=\"title\">Silver</h1>\n <p>Welcome</p>"
        case .css:
            file = "styles.css"
            body = " .title {\n-  color: #555555;\n+  color: #008888;\n   font-size: 24px;\n }"
        case .sql:
            file = "query.sql"
            body = " -- Active users\n-SELECT name FROM users LIMIT 10;\n+SELECT name FROM users LIMIT 20;"
        case .json:
            file = "package.json"
            body = " {\n-  \"name\": \"hello\",\n+  \"name\": \"silver\",\n   \"private\": true\n }"
        }
        return "diff --git a/\(file) b/\(file)\n--- a/\(file)\n+++ b/\(file)\n@@ -1,5 +1,5 @@\n" + body
    }
}
