import Foundation
import Testing
@testable import SilverCore

private func patch(_ body: String, path: String = "file.php") -> String {
    "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1,20 +1,20 @@\n" + body
}

private func contents(_ tokens: [SyntaxToken]?, in text: String, kind: SyntaxKind) -> [String] {
    (tokens ?? []).filter { $0.kind == kind }.map { (text as NSString).substring(with: $0.range) }
}

@Test func phpDiffHighlightsImportsAndCode() throws {
    for split in [false, true] {
        let layout = DiffLayout(text: patch("+use App\\Services\\SystemMigration\\LegacyCommercialFormImportService;\n+$message = \"Hello\"; // import 42\n+return count($items) + 42;"), sideBySide: split)
        let syntax = DiffSyntax(layout: layout, sideBySide: split)
        let lines = layout.rows.compactMap { row -> (DiffLine, [SyntaxToken]?)? in
            guard let line = split ? row.right : row.left, line.kind == .addition else { return nil }
            return (line, (split ? syntax.right : syntax.left)[row.id])
        }
        #expect(lines.count == 3)
        let (importLine, importTokens) = lines[0]
        #expect(contents(importTokens, in: importLine.content, kind: .keyword) == ["use"])
        #expect(contents(importTokens, in: importLine.content, kind: .type).last == "LegacyCommercialFormImportService")
        let (stringLine, stringTokens) = lines[1]
        #expect(contents(stringTokens, in: stringLine.content, kind: .variable) == ["$message"])
        #expect(contents(stringTokens, in: stringLine.content, kind: .string) == ["\"Hello\""])
        #expect(contents(stringTokens, in: stringLine.content, kind: .comment) == ["// import 42"])
        let (returnLine, returnTokens) = lines[2]
        #expect(contents(returnTokens, in: returnLine.content, kind: .function) == ["count"])
        #expect(contents(returnTokens, in: returnLine.content, kind: .number) == ["42"])
    }
}

@Test func diffSyntaxTracksEachRevisionThroughHiddenContext() throws {
    for split in [false, true] {
        let body = "-/* removed comment\n+let value = 1;\n" + Array(repeating: " unchanged", count: 12).joined(separator: "\n") + "\n-return false;\n+return true;\n"
        let layout = DiffLayout(text: patch(body, path: "file.ts"), sideBySide: split)
        let syntax = DiffSyntax(layout: layout, sideBySide: split)
        let oldRow = try #require(layout.rows.first { $0.left?.content == "return false;" })
        #expect(contents(syntax.left[oldRow.id], in: "return false;", kind: .comment) == ["return false;"])
        let newRow = try #require(layout.rows.first { (split ? $0.right : $0.left)?.content == "return true;" })
        let tokens = (split ? syntax.right : syntax.left)[newRow.id]
        #expect(contents(tokens, in: "return true;", kind: .keyword) == ["return", "true"])
        #expect(contents(tokens, in: "return true;", kind: .comment).isEmpty)
    }
}

@Test func diffSyntaxResetsAcrossHunksAndFiles() throws {
    let text = patch("+/* comment\n@@ -50,1 +50,1 @@\n+return true;\n", path: "file.ts")
        + patch("+plain words 42\n", path: "notes.txt")
        + patch("+return false\n", path: "file.py")
    let layout = DiffLayout(text: text, sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let code = try #require(layout.rows.first { $0.left?.content == "return true;" })
    #expect(contents(syntax.left[code.id], in: "return true;", kind: .keyword) == ["return", "true"])
    let plain = try #require(layout.rows.first { $0.left?.content == "plain words 42" })
    #expect(syntax.left[plain.id] == nil)
    let python = try #require(layout.rows.first { $0.left?.content == "return false" })
    #expect(contents(syntax.left[python.id], in: "return false", kind: .keyword) == ["return"])
}

@Test func syntaxOffsetsUseUTF16AndRespectEscapedQuotes() throws {
    let content = #"let greeting = "Hello 👋 \"friend\""; return 12;"#
    let layout = DiffLayout(text: patch("+" + content, path: "greeting.swift"), sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let row = try #require(layout.rows.first { $0.left?.kind == .addition })
    let tokens = syntax.left[row.id]
    #expect(contents(tokens, in: content, kind: .string) == [#""Hello 👋 \"friend\"""#])
    #expect(contents(tokens, in: content, kind: .keyword) == ["let", "return"])
    #expect(contents(tokens, in: content, kind: .number) == ["12"])
}

@Test func syntaxKeepsMultilineStringsAndCommentMarkersInsideStrings() throws {
    let body = "+const text = `first\n+return 42 // still a string\n+last`; // comment\n+const url = \"https://example.test\";"
    let layout = DiffLayout(text: patch(body, path: "file.js"), sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let middle = try #require(layout.rows.first { $0.left?.content == "return 42 // still a string" })
    #expect(contents(syntax.left[middle.id], in: "return 42 // still a string", kind: .string) == ["return 42 // still a string"])
    let last = try #require(layout.rows.first { $0.left?.content.hasPrefix("const url") == true })
    #expect(contents(syntax.left[last.id], in: last.left!.content, kind: .comment).isEmpty)
}

@Test func syntaxDetectsQuotedPathsAndNewFiles() throws {
    let text = "diff --git a/new b/new\n--- /dev/null\n+++ \"b/folder/new file.php\"\n@@ -0,0 +1,1 @@\n+use App\\Models\\User;"
    let layout = DiffLayout(text: text, sideBySide: true)
    let syntax = DiffSyntax(layout: layout, sideBySide: true)
    let row = try #require(layout.rows.first { $0.right?.kind == .addition })
    #expect(contents(syntax.right[row.id], in: row.right!.content, kind: .keyword) == ["use"])
}

@Test func numericSyntaxLeavesMemberAccessOutsideTheLiteral() throws {
    let content = "let values = [12.description, 0xff, 1.5e-3]"
    let layout = DiffLayout(text: patch("+" + content, path: "file.swift"), sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let row = try #require(layout.rows.first { $0.left?.kind == .addition })
    #expect(contents(syntax.left[row.id], in: content, kind: .number) == ["12", "0xff", "1.5e-3"])
}

private struct LanguageExample: Sendable {
    let path: String
    let source: String
    let keyword: String
    init(_ path: String, _ source: String, _ keyword: String) {
        self.path = path; self.source = source; self.keyword = keyword
    }
}

@Test(arguments: [
    LanguageExample("file.swift", "let total = 42", "let"),
    LanguageExample("file.js", "const total = 42", "const"),
    LanguageExample("file.ts", "export const total: number = 42", "export"),
    LanguageExample("file.jsx", "return <Title count={42} />", "return"),
    LanguageExample("file.tsx", "return <Title count={42} />", "return"),
    LanguageExample("file.py", "return 42 # result", "return"),
    LanguageExample("file.rb", "return 42 # result", "return"),
    LanguageExample("Gemfile", "if true then gem 'silver' end", "if"),
    LanguageExample("file.php", "return $total + 42;", "return"),
    LanguageExample("file.c", "return 42;", "return"),
    LanguageExample("file.cpp", "const int total = 42;", "const"),
    LanguageExample("file.cs", "public int total = 42;", "public"),
    LanguageExample("file.java", "private int total = 42;", "private"),
    LanguageExample("file.kt", "val total = 42", "val"),
    LanguageExample("file.go", "var total = 42", "var"),
    LanguageExample("file.rs", "let total = 42;", "let"),
    LanguageExample("file.dart", "final total = 42;", "final"),
    LanguageExample("file.sh", "export TOTAL=42", "export"),
    LanguageExample(".zshrc", "export TOTAL=42", "export"),
    LanguageExample("file.json", "{\"total\": 42, \"enabled\": true}", "true"),
    LanguageExample("file.jsonc", "{\"enabled\": true} // option", "true"),
    LanguageExample("file.yaml", "enabled: true # option", "true"),
    LanguageExample("file.toml", "enabled = true # option", "true"),
    LanguageExample("file.sql", "SELECT name FROM users LIMIT 42;", "SELECT"),
    LanguageExample("file.css", ".title { color: #00aaaa; }", "color"),
    LanguageExample("file.scss", "$total: 42; .title { color: red; }", "color")
])
private func syntaxHighlightsMultipleLanguages(example: LanguageExample) throws {
    for split in [false, true] {
        let layout = DiffLayout(text: patch("+" + example.source, path: example.path), sideBySide: split)
        let syntax = DiffSyntax(layout: layout, sideBySide: split)
        let row = try #require(layout.rows.first { (split ? $0.right : $0.left)?.kind == .addition })
        let tokens = (split ? syntax.right : syntax.left)[row.id]
        #expect(contents(tokens, in: example.source, kind: .keyword).contains(example.keyword))
    }
}

@Test(arguments: ["index.html", "file.xml", "icon.svg"])
func markupHighlightsTagsAndAttributesWithoutColouringText(path: String) throws {
    let source = #"<title class="heading">return 42</title> <!-- note -->"#
    let layout = DiffLayout(text: patch("+" + source, path: path), sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let row = try #require(layout.rows.first { $0.left?.kind == .addition })
    let tokens = syntax.left[row.id]
    #expect(contents(tokens, in: source, kind: .type) == ["title", "title"])
    #expect(contents(tokens, in: source, kind: .variable) == ["class"])
    #expect(contents(tokens, in: source, kind: .string) == [#""heading""#])
    #expect(contents(tokens, in: source, kind: .comment) == ["<!-- note -->"])
    #expect(contents(tokens, in: source, kind: .keyword).isEmpty)
    #expect(contents(tokens, in: source, kind: .number).isEmpty)
}

@Test func markupCommentsAndAttributesCanContinueAcrossLines() throws {
    let body = "+<!-- note\n+<div>comment</div>\n+-->\n+<div class=\"first\n+second\">Content</div>"
    let layout = DiffLayout(text: patch(body, path: "index.html"), sideBySide: false)
    let syntax = DiffSyntax(layout: layout, sideBySide: false)
    let comment = try #require(layout.rows.first { $0.left?.content == "<div>comment</div>" })
    #expect(contents(syntax.left[comment.id], in: comment.left!.content, kind: .comment) == ["<div>comment</div>"])
    let attribute = try #require(layout.rows.first { $0.left?.content.hasPrefix("second") == true })
    #expect(contents(syntax.left[attribute.id], in: attribute.left!.content, kind: .string) == ["second\""])
    #expect(contents(syntax.left[attribute.id], in: attribute.left!.content, kind: .type) == ["div"])
}
