import Foundation

public enum SyntaxKind: Sendable { case keyword, string, comment, number, type, function, variable }

public struct SyntaxToken: Sendable {
    /// UTF-16 offsets into the source content, excluding the diff marker.
    public let range: NSRange
    public let kind: SyntaxKind
}

/// Highlights each revision independently, including context hidden by folds.
public struct DiffSyntax: Sendable {
    public private(set) var left: [Int: [SyntaxToken]] = [:]
    public private(set) var right: [Int: [SyntaxToken]] = [:]

    public init(layout: DiffLayout, sideBySide: Bool) {
        var before = SyntaxLexer()
        var after = SyntaxLexer()
        for row in layout.rows {
            if let line = row.left, line.kind == .metadata {
                if line.text.hasPrefix("diff --git ") {
                    before = SyntaxLexer(); after = SyntaxLexer()
                } else if line.text.hasPrefix("--- ") {
                    before = SyntaxLexer(path: Self.path(from: line.text))
                } else if line.text.hasPrefix("+++ ") {
                    after = SyntaxLexer(path: Self.path(from: line.text))
                }
                continue
            }
            if row.left?.kind == .hunk {
                // Missing lines between hunks cannot reliably carry lexical state.
                before.reset(); after.reset()
                continue
            }
            if sideBySide {
                if let line = row.left, line.kind == .context || line.kind == .deletion {
                    if before.isSupported { left[row.id] = before.tokens(in: line.content) }
                }
                if let line = row.right, line.kind == .context || line.kind == .addition {
                    if after.isSupported { right[row.id] = after.tokens(in: line.content) }
                }
            } else if let line = row.left {
                switch line.kind {
                case .context:
                    _ = before.tokens(in: line.content)
                    if after.isSupported { left[row.id] = after.tokens(in: line.content) }
                case .deletion:
                    if before.isSupported { left[row.id] = before.tokens(in: line.content) }
                case .addition:
                    if after.isSupported { left[row.id] = after.tokens(in: line.content) }
                default: break
                }
            }
        }
    }

    private static func path(from header: String) -> String {
        var path = String(header.dropFirst(4)).components(separatedBy: "\t")[0]
        // Git quotes paths containing special characters. The extension is still ASCII.
        if path.hasPrefix("\""), path.hasSuffix("\"") { path = String(path.dropFirst().dropLast()) }
        return path
    }
}

private struct SyntaxLexer {
    private static let numberPattern = try! NSRegularExpression(pattern: #"(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|[0-9][0-9_]*(?:\.[0-9][0-9_]*)?(?:[eE][+-]?[0-9][0-9_]*)?)"#)

    private struct Language {
        var keywords: Set<String>
        var lineComments: [String] = []
        var blockComments = false
        var tripleQuotes = false
        var backticks = false
        var variables = false
        var markup = false
        var css = false
        var caseInsensitive = false

        init(_ words: String, lineComments: [String] = [], blockComments: Bool = false,
             tripleQuotes: Bool = false, backticks: Bool = false, variables: Bool = false,
             markup: Bool = false, css: Bool = false, caseInsensitive: Bool = false) {
            keywords = Set(words.split(separator: " ").map(String.init))
            self.lineComments = lineComments
            self.blockComments = blockComments
            self.tripleQuotes = tripleQuotes
            self.backticks = backticks
            self.variables = variables
            self.markup = markup
            self.css = css
            self.caseInsensitive = caseInsensitive
        }

        static func forPath(_ path: String) -> Language? {
            let name = (path as NSString).lastPathComponent.lowercased()
            let ext = (name as NSString).pathExtension
            switch ext {
            case "swift":
                return Language("actor any as associatedtype async await borrowing break case catch class consuming continue convenience copy default defer deinit didSet distributed do dynamic each else enum extension fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let macro mutating nil nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self sending set some static struct subscript super switch throw throws true try typealias unowned var weak where while willSet", lineComments: ["//"], blockComments: true, tripleQuotes: true)
            case "php", "phtml":
                return Language("abstract and array as bool break callable case catch class clone const continue declare default die do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum eval exit extends false final finally float fn for foreach function global goto if implements include include_once instanceof insteadof int interface isset list match mixed namespace new null object or parent print private protected public readonly require require_once return self static string switch throw trait true try unset use var void while xor yield", lineComments: ["//", "#"], blockComments: true, variables: true)
            case "py", "pyw":
                return Language("and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return True try type while with yield", lineComments: ["#"], tripleQuotes: true)
            case "rb", "rake", "gemspec":
                return Language("alias and begin break case class def defined do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield", lineComments: ["#"])
            case "sh", "bash", "zsh", "fish":
                return Language("case do done elif else esac export fi for function if in local readonly return select then until while", lineComments: ["#"], backticks: true, variables: true)
            case "json", "jsonc":
                return Language("true false null", lineComments: ext == "jsonc" ? ["//"] : [], blockComments: ext == "jsonc")
            case "yaml", "yml", "toml":
                return Language("true false null True False None yes no", lineComments: ["#"], tripleQuotes: ext == "toml")
            case "html", "htm", "xml", "svg", "xhtml":
                return Language("", markup: true)
            case "css", "scss", "sass", "less":
                return Language("important inherit initial unset revert auto none solid block flex grid relative absolute fixed sticky", lineComments: ext == "css" ? [] : ["//"], blockComments: true, variables: true, css: true)
            case "sql":
                return Language("add all alter and any as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end exists false foreign from full grant group having in index inner insert into is join key left like limit not null offset on or order outer primary references right rollback select set table then true truncate union unique update using values view when where with", lineComments: ["--"], blockComments: true, caseInsensitive: true)
            case "js", "jsx", "mjs", "cjs", "ts", "tsx", "java", "kt", "kts", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "go", "rs", "dart":
                return Language("abstract as async await boolean bool break byte case catch char class const continue debugger default defer delete do double dyn else enum export extends extern false final finally float fn for from func function go if impl implements import in instanceof int interface internal is let long match mod move mut namespace native new nil null nullptr of operator override package private protected pub public readonly ref register return sealed self short signed sizeof static string struct super switch synchronized template this throw throws trait true try type typedef typeof uint union unknown unsafe unsigned use using val var virtual void volatile where while with yield", lineComments: ["//"], blockComments: true, backticks: ["js", "jsx", "mjs", "cjs", "ts", "tsx", "go"].contains(ext))
            default:
                if ["gemfile", "rakefile"].contains(name) { return forPath("file.rb") }
                if [".bashrc", ".zshrc", ".bash_profile", ".zprofile"].contains(name) { return forPath("file.sh") }
                return nil
            }
        }
    }

    private struct Continuation {
        let delimiter: [UInt16]
        let kind: SyntaxKind
        let escapes: Bool
    }
    private var language: Language?
    private var continuation: Continuation?
    private var inMarkupTag = false
    private var expectsTagName = false
    var isSupported: Bool { language != nil }

    init(path: String = "") { language = Language.forPath(path) }
    mutating func reset() { continuation = nil; inMarkupTag = false; expectsTagName = false }

    mutating func tokens(in text: String) -> [SyntaxToken] {
        guard let language else { return [] }
        let source = text as NSString
        let units = Array(text.utf16)
        var result: [SyntaxToken] = []
        var index = 0
        func matches(_ delimiter: [UInt16], at position: Int) -> Bool {
            position + delimiter.count <= units.count && units[position..<(position + delimiter.count)].elementsEqual(delimiter)
        }
        func append(_ start: Int, _ end: Int, _ kind: SyntaxKind) {
            result.append(SyntaxToken(range: NSRange(location: start, length: end - start), kind: kind))
        }
        func isWord(_ c: UInt16) -> Bool {
            c == 95 || (65...90).contains(c) || (97...122).contains(c) || c >= 128
        }
        func isDigit(_ c: UInt16) -> Bool { (48...57).contains(c) }
        func consume(_ state: Continuation, from start: Int) -> Int {
            var cursor = start
            while cursor < units.count {
                if state.escapes && units[cursor] == 92 { cursor = min(units.count, cursor + 2); continue }
                if matches(state.delimiter, at: cursor) {
                    continuation = nil
                    return cursor + state.delimiter.count
                }
                cursor += 1
            }
            return units.count
        }
        while index < units.count {
            let start = index
            if let state = continuation {
                index = consume(state, from: index)
                append(start, index, state.kind)
                continue
            }
            if language.markup {
                if matches(Array("<!--".utf16), at: index) {
                    let state = Continuation(delimiter: Array("-->".utf16), kind: .comment, escapes: false)
                    continuation = state
                    index = consume(state, from: index + 4)
                    append(start, index, .comment)
                    continue
                }
                if units[index] == 60 {
                    inMarkupTag = true; expectsTagName = true
                    index += 1
                    continue
                }
                if units[index] == 62 {
                    inMarkupTag = false; expectsTagName = false
                    index += 1
                    continue
                }
                if !inMarkupTag { index += 1; continue }
            }
            if language.lineComments.contains(where: { matches(Array($0.utf16), at: index) }) {
                append(index, units.count, .comment)
                break
            }
            if language.blockComments && matches([47, 42], at: index) {
                let state = Continuation(delimiter: [42, 47], kind: .comment, escapes: false)
                continuation = state
                index = consume(state, from: index + 2)
                append(start, index, .comment)
                continue
            }
            let c = units[index]
            if c == 34 || c == 39 || (c == 96 && language.backticks) {
                let triple = language.tripleQuotes && matches([c, c, c], at: index)
                let delimiter: [UInt16] = triple ? [c, c, c] : [c]
                let state = Continuation(delimiter: delimiter, kind: .string, escapes: true)
                continuation = state
                index = consume(state, from: index + delimiter.count)
                // Ordinary quotes stop at the line boundary; multiline forms retain state.
                if !triple && c != 96 && !language.markup { continuation = nil }
                append(start, index, .string)
                continue
            }
            if language.variables && c == 36 {
                index += 1
                while index < units.count && (isWord(units[index]) || isDigit(units[index])) { index += 1 }
                append(start, index, .variable)
                continue
            }
            if language.css && c == 35 {
                index += 1
                while index < units.count && (isDigit(units[index]) || (65...70).contains(units[index]) || (97...102).contains(units[index])) { index += 1 }
                if [3, 4, 6, 8].contains(index - start - 1), index == units.count || !isWord(units[index]) {
                    append(start, index, .number)
                    continue
                }
                index = start + 1
                continue
            }
            if isDigit(c) {
                let range = NSRange(location: index, length: units.count - index)
                let match = Self.numberPattern.firstMatch(in: text, options: .anchored, range: range)
                index = match.map { NSMaxRange($0.range) } ?? (index + 1)
                append(start, index, .number)
                continue
            }
            if isWord(c) || (language.css && (c == 45 || c == 64)) {
                index += 1
                while index < units.count && (isWord(units[index]) || isDigit(units[index]) || ((language.css || language.markup) && units[index] == 45)) { index += 1 }
                let word = source.substring(with: NSRange(location: start, length: index - start))
                var next = index
                while next < units.count && (units[next] == 32 || units[next] == 9) { next += 1 }
                if language.markup {
                    append(start, index, expectsTagName ? .type : .variable)
                    expectsTagName = false
                }
                else if language.css && word.hasPrefix("--") { append(start, index, .variable) }
                else if language.css && (c == 64 || (next < units.count && units[next] == 58)) { append(start, index, .keyword) }
                else if language.css && start > 0 && units[start - 1] == 46 { append(start, index, .type) }
                else if language.keywords.contains(language.caseInsensitive ? word.lowercased() : word) { append(start, index, .keyword) }
                else if (65...90).contains(c) { append(start, index, .type) }
                else if next < units.count && units[next] == 40 { append(start, index, .function) }
                continue
            }
            index += 1
        }
        return result
    }
}
