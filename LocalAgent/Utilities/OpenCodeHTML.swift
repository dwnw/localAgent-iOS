import Foundation

/// Direct Swift port of opencode's `packages/core/src/tool/html-markdown.ts`
/// and `extractTextFromHTML` in `packages/core/src/tool/plugin/webfetch.ts`.
enum OpenCodeHTML {
    static let maxMarkdownBytes = 5 * 1024 * 1024

    /// Matches `String.prototype.trim()` (ECMAScript whitespace and line terminators).
    static func jsTrim(_ value: String) -> String {
        let scalars = Array(value.unicodeScalars)
        func isJSWhitespace(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x0009...0x000D, 0x0020, 0x00A0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
                return true
            default:
                return false
            }
        }
        var start = 0
        var end = scalars.count
        while start < end, isJSWhitespace(scalars[start]) { start += 1 }
        while end > start, isJSWhitespace(scalars[end - 1]) { end -= 1 }
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    static func decodeEntities(_ input: String, inAttribute: Bool = false) -> String {
        guard input.contains("&") else { return input }
        let scalars = Array(input.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "&",
               let entity = decodeEntity(in: scalars, at: index, inAttribute: inAttribute) {
                output.append(contentsOf: entity.text.unicodeScalars)
                index = entity.next
                continue
            }
            output.append(scalars[index])
            index += 1
        }
        return String(output)
    }

    /// Decodes one HTML character reference beginning at `index`, following
    /// htmlparser2's text (legacy) or attribute decoding rules.
    static func decodeEntity(
        in scalars: [Unicode.Scalar],
        at index: Int,
        inAttribute: Bool
    ) -> (text: String, next: Int)? {
        guard index < scalars.count, scalars[index] == "&" else { return nil }
        if index + 2 < scalars.count, scalars[index + 1] == "#" {
            var cursor = index + 2
            var radix = 10
            if cursor < scalars.count, scalars[cursor] == "x" || scalars[cursor] == "X" {
                radix = 16
                cursor += 1
            }
            let digitsStart = cursor
            while cursor < scalars.count {
                let value = scalars[cursor].value
                let valid: Bool
                if radix == 16 {
                    valid = (48...57).contains(value) || (65...70).contains(value) || (97...102).contains(value)
                } else {
                    valid = (48...57).contains(value)
                }
                if !valid { break }
                cursor += 1
            }
            if cursor > digitsStart {
                let digits = String(String.UnicodeScalarView(scalars[digitsStart..<cursor]))
                let decoded = UInt32(digits, radix: radix).map(numericReplacement) ?? "\u{FFFD}"
                if cursor < scalars.count, scalars[cursor] == ";" { cursor += 1 }
                return (decoded, cursor)
            }
        }
        var cursor = index + 1
        while cursor < scalars.count {
            let value = scalars[cursor].value
            if (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value) {
                cursor += 1
            } else {
                break
            }
        }
        let nameEnd = cursor
        guard nameEnd > index + 1 else { return nil }
        let name = String(String.UnicodeScalarView(scalars[(index + 1)..<nameEnd]))
        if nameEnd < scalars.count, scalars[nameEnd] == ";" {
            if let replacement = OpenCodeHTMLEntities.map[name + ";"] {
                return (replacement, nameEnd + 1)
            }
        }
        let characters = Array(name)
        var length = characters.count
        while length > 0 {
            let candidate = String(characters[0..<length])
            if let replacement = OpenCodeHTMLEntities.map[candidate] {
                let after = index + 1 + length
                if inAttribute, length < characters.count {
                    let next = characters[length]
                    let value = next.unicodeScalars.first?.value ?? 0
                    let alnum = (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
                    if alnum || next == "=" {
                        length -= 1
                        continue
                    }
                } else if inAttribute, after < scalars.count, scalars[after] == "=" {
                    length -= 1
                    continue
                }
                return (replacement, after)
            }
            length -= 1
        }
        return nil
    }

    private static func numericReplacement(_ value: UInt32) -> String {
        if value == 0 || value > 0x10FFFF || (0xD800...0xDFFF).contains(value) {
            return "\u{FFFD}"
        }
        let windows1252: [UInt32: UInt32] = [
            0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026,
            0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160,
            0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019,
            0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
            0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153,
            0x9E: 0x017E, 0x9F: 0x0178
        ]
        let mapped = windows1252[value] ?? value
        if let scalar = UnicodeScalar(mapped) { return String(scalar) }
        return "\u{FFFD}"
    }

    static func extractTextFromHTML(_ html: String) -> String {
        var text = ""
        var skipDepth = 0
        let skipped: Set<String> = ["script", "style", "noscript", "iframe", "object", "embed"]
        let parser = HTMLStreamParser(
            html: html,
            onOpen: { name, _ in
                if skipDepth > 0 || skipped.contains(name) {
                    skipDepth += 1
                }
            },
            onText: { value in
                if skipDepth == 0 { text += value }
            },
            onClose: { _ in
                if skipDepth > 0 { skipDepth -= 1 }
            }
        )
        parser.parse()
        return Self.jsTrim(text)
    }

    static func convertHTMLToMarkdown(_ html: String) -> String {
        let converter = MarkdownConverter()
        let parser = HTMLStreamParser(
            html: html,
            onOpen: converter.openTag,
            onText: converter.onText,
            onClose: converter.closeTag
        )
        parser.parse()
        return converter.finish()
    }
}

// MARK: - HTML parser

private final class HTMLStreamParser {
    private let scalars: [Unicode.Scalar]
    private let onOpen: (String, [String: String]) -> Void
    private let onText: (String) -> Void
    private let onClose: (String) -> Void
    private enum ForeignContext {
        case none
        case svg
        case mathML
    }

    private var stack: [String] = []
    private var foreignContext: [ForeignContext] = [.none]
    private var pendingText = String.UnicodeScalarView()

    private var isInForeignContext: Bool {
        (foreignContext.last ?? .none) != .none
    }

    private static let voidElements: Set<String> = [
        "area", "base", "basefont", "br", "col", "command", "embed", "frame",
        "hr", "img", "input", "isindex", "keygen", "link", "meta", "param",
        "source", "track", "wbr"
    ]

    private static let openImpliesClose: [String: Set<String>] = {
        let p: Set<String> = ["p"]
        let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6", "p"]
        let form: Set<String> = ["input", "option", "optgroup", "select", "button", "datalist", "textarea"]
        let tableSection: Set<String> = ["thead", "tbody"]
        return [
            "tr": ["tr", "th", "td"],
            "th": ["th"],
            "td": ["thead", "th", "td"],
            "body": ["head", "link", "script"],
            "a": ["a"],
            "li": ["li"],
            "p": p,
            "h1": headings, "h2": headings, "h3": headings,
            "h4": headings, "h5": headings, "h6": headings,
            "select": form, "input": form, "output": form,
            "button": form, "datalist": form, "textarea": form,
            "option": ["option"],
            "optgroup": ["optgroup", "option"],
            "dd": ["dd", "dt"], "dt": ["dd", "dt"],
            "address": p, "article": p, "aside": p, "blockquote": p,
            "details": p, "div": p, "dl": p, "fieldset": p,
            "figcaption": p, "figure": p, "footer": p, "form": p,
            "header": p, "hr": p, "main": p, "nav": p, "ol": p,
            "pre": p, "section": p, "table": p, "ul": p,
            "rt": ["rt", "rp"], "rp": ["rt", "rp"],
            "tbody": tableSection, "tfoot": tableSection
        ]
    }()

    private static let rawTextTags: Set<String> = [
        "script", "style", "iframe", "noembed", "noframes", "xmp", "plaintext"
    ]
    private static let rcdataTags: Set<String> = ["title", "textarea"]

    private static let foreignContextElements: Set<String> = ["math", "svg"]
    private static let htmlIntegrationElements: Set<String> = [
        "mi", "mo", "mn", "ms", "mtext", "annotation-xml", "foreignObject", "desc", "title"
    ]
    private static let svgTagNameAdjustments: [String: String] = [
        "altglyph": "altGlyph",
        "altglyphdef": "altGlyphDef",
        "altglyphitem": "altGlyphItem",
        "animatecolor": "animateColor",
        "animatemotion": "animateMotion",
        "animatetransform": "animateTransform",
        "clippath": "clipPath",
        "feblend": "feBlend",
        "fecolormatrix": "feColorMatrix",
        "fecomponenttransfer": "feComponentTransfer",
        "fecomposite": "feComposite",
        "feconvolvematrix": "feConvolveMatrix",
        "fediffuselighting": "feDiffuseLighting",
        "fedisplacementmap": "feDisplacementMap",
        "fedistantlight": "feDistantLight",
        "fedropshadow": "feDropShadow",
        "feflood": "feFlood",
        "fefunca": "feFuncA",
        "fefuncb": "feFuncB",
        "fefuncg": "feFuncG",
        "fefuncr": "feFuncR",
        "fegaussianblur": "feGaussianBlur",
        "feimage": "feImage",
        "femerge": "feMerge",
        "femergenode": "feMergeNode",
        "femorphology": "feMorphology",
        "feoffset": "feOffset",
        "fepointlight": "fePointLight",
        "fespecularlighting": "feSpecularLighting",
        "fespotlight": "feSpotLight",
        "fetile": "feTile",
        "feturbulence": "feTurbulence",
        "foreignobject": "foreignObject",
        "glyphref": "glyphRef",
        "lineargradient": "linearGradient",
        "radialgradient": "radialGradient",
        "textpath": "textPath"
    ]

    init(
        html: String,
        onOpen: @escaping (String, [String: String]) -> Void,
        onText: @escaping (String) -> Void,
        onClose: @escaping (String) -> Void
    ) {
        self.scalars = Array(html.unicodeScalars)
        self.onOpen = onOpen
        self.onText = onText
        self.onClose = onClose
    }

    func parse() {
        var index = 0
        let count = scalars.count
        while index < count {
            let scalar = scalars[index]
            if scalar != "<" {
                if scalar == "&",
                   let entity = OpenCodeHTML.decodeEntity(in: scalars, at: index, inAttribute: false) {
                    flushText()
                    onText(entity.text)
                    index = entity.next
                    continue
                }
                pendingText.append(scalar)
                index += 1
                continue
            }
            guard index + 1 < count else {
                pendingText.append(scalar)
                break
            }
            let next = scalars[index + 1]
            if next == "!" {
                flushText()
                if starts(with: "<!--", at: index) {
                    if let end = findSequence("-->", from: index + 4) {
                        index = end + 3
                    } else {
                        index = count
                    }
                } else if matchesCaseInsensitive("<![CDATA[", at: index) {
                    if let end = findSequence("]]>", from: index + 9) {
                        if isInForeignContext {
                            let value = String(String.UnicodeScalarView(scalars[(index + 9)..<end]))
                            if !value.isEmpty { onText(value) }
                        }
                        index = end + 3
                    } else {
                        index = count
                    }
                } else {
                    if let end = findScalar(">", from: index + 2) {
                        index = end + 1
                    } else {
                        index = count
                    }
                }
                continue
            }
            if next == "?" {
                flushText()
                if let end = findScalar(">", from: index + 2) {
                    index = end + 1
                } else {
                    index = count
                }
                continue
            }
            if next == "/" {
                var cursor = index + 2
                if cursor < count, isASCIIAlpha(scalars[cursor]) {
                    flushText()
                    let name = readTagName(&cursor)
                    if let end = findScalar(">", from: cursor) {
                        index = end + 1
                    } else {
                        index = count
                    }
                    closeTag(name)
                    continue
                }
                flushText()
                if let end = findScalar(">", from: index + 2) {
                    index = end + 1
                } else {
                    index = count
                }
                continue
            }
            if isASCIIAlpha(next) {
                flushText()
                index = parseOpenTag(at: index)
                continue
            }
            pendingText.append(scalar)
            index += 1
        }
        flushText()
        while let name = stack.popLast() {
            onClose(name)
        }
    }

    private func flushText() {
        guard !pendingText.isEmpty else { return }
        let raw = String(pendingText)
        pendingText = String.UnicodeScalarView()
        onText(raw)
    }

    private func parseOpenTag(at start: Int) -> Int {
        let inForeignContext = isInForeignContext
        var cursor = start + 1
        let name = readTagName(&cursor)
        var attributes: [String: String] = [:]
        let count = scalars.count
        var selfClosing = false
        while cursor < count {
            skipWhitespace(&cursor)
            guard cursor < count else { break }
            let scalar = scalars[cursor]
            if scalar == ">" {
                cursor += 1
                break
            }
            if scalar == "/" {
                if cursor + 1 < count, scalars[cursor + 1] == ">" {
                    selfClosing = true
                    cursor += 2
                    break
                }
                cursor += 1
                continue
            }
            let nameStart = cursor
            while cursor < count {
                let value = scalars[cursor]
                if isWhitespace(value) || value == "=" || value == ">" || value == "/" { break }
                cursor += 1
            }
            let attributeName = String(String.UnicodeScalarView(scalars[nameStart..<cursor]))
                .lowercased()
            skipWhitespace(&cursor)
            var value = ""
            if cursor < count, scalars[cursor] == "=" {
                cursor += 1
                skipWhitespace(&cursor)
                if cursor < count, scalars[cursor] == "\"" || scalars[cursor] == "'" {
                    let quote = scalars[cursor]
                    cursor += 1
                    let valueStart = cursor
                    while cursor < count, scalars[cursor] != quote { cursor += 1 }
                    value = OpenCodeHTML.decodeEntities(
                        String(String.UnicodeScalarView(scalars[valueStart..<cursor])),
                        inAttribute: true
                    )
                    if cursor < count { cursor += 1 }
                } else {
                    let valueStart = cursor
                    while cursor < count {
                        let current = scalars[cursor]
                        if isWhitespace(current) || current == ">" { break }
                        cursor += 1
                    }
                    value = OpenCodeHTML.decodeEntities(
                        String(String.UnicodeScalarView(scalars[valueStart..<cursor])),
                        inAttribute: true
                    )
                }
            }
            if !attributeName.isEmpty, attributes[attributeName] == nil {
                attributes[attributeName] = value
            }
        }
        let special = !inForeignContext && !HTMLStreamParser.voidElements.contains(name)
            && (HTMLStreamParser.rawTextTags.contains(name)
                || HTMLStreamParser.rcdataTags.contains(name)
                || name == "plaintext")
        emitOpenTag(name, attributes: attributes)
        if selfClosing, isInForeignContext, !HTMLStreamParser.voidElements.contains(name) {
            popElement()
            return cursor
        }
        if special {
            let contentStart = cursor
            if name == "plaintext" {
                if contentStart < count {
                    onText(String(String.UnicodeScalarView(scalars[contentStart..<count])))
                }
                return count
            }
            if let closeStart = findRawClose(tag: name, from: contentStart) {
                let content = String(String.UnicodeScalarView(scalars[contentStart..<closeStart]))
                if !content.isEmpty {
                    if HTMLStreamParser.rcdataTags.contains(name) {
                        processRCDATA(content, tag: name)
                    } else {
                        onText(content)
                    }
                }
                var closeCursor = closeStart + 2 + name.count
                if let end = findScalar(">", from: closeCursor) {
                    closeCursor = end + 1
                } else {
                    closeCursor = count
                }
                closeTag(name)
                return closeCursor
            }
            if contentStart < count {
                let content = String(String.UnicodeScalarView(scalars[contentStart..<count]))
                if HTMLStreamParser.rcdataTags.contains(name) {
                    processRCDATA(content, tag: name)
                } else {
                    onText(content)
                }
            }
            return count
        }
        return cursor
    }

    /// Mirrors htmlparser2's RCDATA state (`<title>`, `<textarea>`): entities
    /// are decoded as separate text chunks except when encountered while
    /// matching a potential closing tag prefix.
    private func processRCDATA(_ content: String, tag: String) {
        let characters = Array(content.unicodeScalars)
        let target = Array(("</" + tag).unicodeScalars).map(\.value)
        var sequence = 0
        var index = 0
        func lower(_ value: UInt32) -> UInt32 {
            (65...90).contains(value) ? value + 32 : value
        }
        while index < characters.count {
            let scalar = characters[index]
            let lowerValue = lower(scalar.value)
            if sequence == target.count { sequence = 0 }
            if sequence > 0, lowerValue == target[sequence] {
                pendingText.append(scalar)
                sequence += 1
                index += 1
                continue
            }
            if sequence == 0 {
                if lowerValue == target[0] {
                    pendingText.append(scalar)
                    sequence = 1
                    index += 1
                    continue
                }
                if scalar == "&",
                   let entity = OpenCodeHTML.decodeEntity(in: characters, at: index, inAttribute: false) {
                    flushText()
                    onText(entity.text)
                    index = entity.next
                    continue
                }
                pendingText.append(scalar)
                index += 1
                continue
            }
            pendingText.append(scalar)
            sequence = scalar == "<" ? 1 : 0
            index += 1
        }
        flushText()
    }

    private func readTagName(_ cursor: inout Int) -> String {
        let start = cursor
        let count = scalars.count
        while cursor < count {
            let value = scalars[cursor]
            if isWhitespace(value) || value == "/" || value == ">" { break }
            cursor += 1
        }
        let name = String(String.UnicodeScalarView(scalars[start..<cursor])).lowercased()
        if foreignContext.last == .svg {
            return HTMLStreamParser.svgTagNameAdjustments[name] ?? name
        }
        if foreignContext.count > 1,
           let adjusted = HTMLStreamParser.svgTagNameAdjustments[name],
           stack.contains(adjusted) {
            return adjusted
        }
        if !isInForeignContext, name == "image" {
            return "img"
        }
        return name
    }

    private func emitOpenTag(_ name: String, attributes: [String: String]) {
        if name == "form", stack.contains("form") { return }
        if let implies = HTMLStreamParser.openImpliesClose[name] {
            while let top = stack.last, implies.contains(top) {
                popElement()
            }
        }
        let isVoid = HTMLStreamParser.voidElements.contains(name)
        if !isVoid {
            stack.append(name)
            if name == "svg" {
                foreignContext.append(.svg)
            } else if name == "math" {
                foreignContext.append(.mathML)
            } else if HTMLStreamParser.htmlIntegrationElements.contains(name) {
                foreignContext.append(.none)
            }
        }
        onOpen(name, attributes)
        if isVoid {
            onClose(name)
        }
    }

    private func popElement() {
        guard let name = stack.popLast() else { return }
        if HTMLStreamParser.foreignContextElements.contains(name)
            || HTMLStreamParser.htmlIntegrationElements.contains(name) {
            if foreignContext.count > 1 {
                foreignContext.removeLast()
            }
        }
        onClose(name)
    }

    private func closeTag(_ name: String) {
        if HTMLStreamParser.voidElements.contains(name) {
            if name == "br" {
                onOpen("br", [:])
                onClose("br")
            }
            return
        }
        if let position = stack.lastIndex(of: name) {
            while stack.count - 1 > position {
                popElement()
            }
            popElement()
        } else if name == "p" {
            emitOpenTag("p", attributes: [:])
            if let top = stack.last, top == "p" {
                popElement()
            }
        }
    }

    private func skipWhitespace(_ cursor: inout Int) {
        while cursor < scalars.count, isWhitespace(scalars[cursor]) {
            cursor += 1
        }
    }

    private func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\u{000C}" || scalar == "\r"
    }

    private func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (65...90).contains(value) || (97...122).contains(value)
    }

    private func starts(with string: String, at index: Int) -> Bool {
        let target = Array(string.unicodeScalars)
        guard index + target.count <= scalars.count else { return false }
        for offset in 0..<target.count where scalars[index + offset] != target[offset] {
            return false
        }
        return true
    }

    private func matchesCaseInsensitive(_ string: String, at index: Int) -> Bool {
        let target = Array(string.unicodeScalars)
        guard index + target.count <= scalars.count else { return false }
        for offset in 0..<target.count {
            let lhs = scalars[index + offset].value
            let rhs = target[offset].value
            let lowerLhs = (65...90).contains(lhs) ? lhs + 32 : lhs
            let lowerRhs = (65...90).contains(rhs) ? rhs + 32 : rhs
            if lowerLhs != lowerRhs { return false }
        }
        return true
    }

    private func findScalar(_ scalar: Unicode.Scalar, from start: Int) -> Int? {
        guard start < scalars.count else { return nil }
        var index = start
        while index < scalars.count {
            if scalars[index] == scalar { return index }
            index += 1
        }
        return nil
    }

    private func findSequence(_ sequence: String, from start: Int) -> Int? {
        let target = Array(sequence.unicodeScalars)
        guard !target.isEmpty, start < scalars.count else { return nil }
        var index = start
        while index + target.count <= scalars.count {
            var matched = true
            for offset in 0..<target.count where scalars[index + offset] != target[offset] {
                matched = false
                break
            }
            if matched { return index }
            index += 1
        }
        return nil
    }

    private func findRawClose(tag: String, from start: Int) -> Int? {
        let target = Array(("</" + tag).unicodeScalars)
        guard start < scalars.count else { return nil }
        var index = start
        while index + target.count <= scalars.count {
            if matchesCaseInsensitive(String(String.UnicodeScalarView(target)), at: index) {
                let after = index + target.count
                if after >= scalars.count {
                    return index
                }
                let scalar = scalars[after]
                if isWhitespace(scalar) || scalar == ">" || scalar == "/" {
                    return index
                }
            }
            index += 1
        }
        return nil
    }
}

// MARK: - Markdown converter

private final class MarkdownConverter {
    private enum Chunk {
        case text(String)
        case raw(String)

        var string: String {
            switch self {
            case .text(let value), .raw(let value): return value
            }
        }
    }

    private final class Marker {
        let index: Int
        let block: Int
        var leadingSpace = false
        let previous: Marker?

        init(index: Int, block: Int, previous: Marker?) {
            self.index = index
            self.block = block
            self.previous = previous
        }
    }

    private final class CodeState {
        let inline: Bool
        var text: String
        var language: String?

        init(inline: Bool, text: String = "", language: String? = nil) {
            self.inline = inline
            self.text = text
            self.language = language
        }
    }

    private final class LinkState {
        let href: String
        let title: String?

        init(href: String, title: String?) {
            self.href = href
            self.title = title
        }
    }

    private final class ListState {
        let ordered: Bool
        var next: Int
        let previous: ListState?

        init(ordered: Bool, next: Int, previous: ListState?) {
            self.ordered = ordered
            self.next = next
            self.previous = previous
        }
    }

    private final class ItemState {
        let indent: String
        let previous: ItemState?

        init(indent: String, previous: ItemState?) {
            self.indent = indent
            self.previous = previous
        }
    }

    private final class TableState {
        let start: Int
        var rows: [[String]] = []
        var row: [String]?
        var caption: String?
        var fallback = false
        let previous: TableState?

        init(start: Int, previous: TableState?) {
            self.start = start
            self.previous = previous
        }
    }

    private final class CellState {
        let start: Int
        init(start: Int) { self.start = start }
    }

    private final class CaptionState {
        let start: Int
        init(start: Int) { self.start = start }
    }

    private final class DetailsState {
        let open: Bool
        var summary = false
        let previous: DetailsState?

        init(open: Bool, previous: DetailsState?) {
            self.open = open
            self.previous = previous
        }
    }

    private final class Frame {
        var suppressed: Bool
        var link: LinkState?
        var suspendedLink: LinkState?
        var marker: Marker?
        var code: CodeState?
        var linkCode: CodeState?
        var resumedCode: CodeState?
        var list: ListState?
        var item: ItemState?
        var table: TableState?
        var cell: CellState?
        var caption: CaptionState?
        var details: DetailsState?

        init(suppressed: Bool) {
            self.suppressed = suppressed
        }
    }

    private static let omitted: Set<String> = [
        "script", "style", "noscript", "iframe", "object", "embed", "meta", "link", "template"
    ]
    private static let blocks: Set<String> = [
        "address", "article", "aside", "details", "dialog", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "header", "main", "nav", "p",
        "section", "summary"
    ]
    private static let contentBytes = OpenCodeHTML.maxMarkdownBytes - 64 * 1024

    private var output: [Chunk] = []
    private var stack: [Frame] = []
    private var pendingSpace = false
    private var pendingIndent = ""
    private var last = ""
    private var quoteDepth = 0
    private var needsQuotePrefix = false
    private var blockCount = 0
    private var depth = 0
    private var stopped = false
    private var outputBytes = 0
    private var activeCode: CodeState?
    private var activeLink: LinkState?
    private var linkOpen = false
    private var activeMarker: Marker?
    private var activeList: ListState?
    private var activeItem: ItemState?
    private var activeTable: TableState?
    private var activeCell: CellState?
    private var tableDepth = 0
    private var fallbackSuppressedDepth = 0
    private var fallbackOmittedDepth = 0
    private var activeDetails: DetailsState?

    private func sliceBytes(_ value: String, bytes: Int) -> String {
        guard bytes > 0 else { return "" }
        if value.utf8.count <= bytes { return value }
        var used = 0
        var scalars = String.UnicodeScalarView()
        for scalar in value.unicodeScalars {
            let code = scalar.value
            let size = code < 0x80 ? 1 : (code < 0x800 ? 2 : (code < 0x10000 ? 3 : 4))
            if used + size > bytes { break }
            used += size
            scalars.append(scalar)
        }
        return String(scalars)
    }

    private func append(_ value: String, content: Bool = false) {
        let limit = content ? Self.contentBytes : OpenCodeHTML.maxMarkdownBytes
        guard !value.isEmpty, outputBytes < limit else { return }
        let bytes = value.utf8.count
        let remaining = limit - outputBytes
        if bytes <= remaining {
            output.append(.text(value))
            outputBytes += bytes
            if let final = value.last { last = String(final) }
            return
        }
        let next = sliceBytes(value, bytes: remaining)
        output.append(.text(next))
        outputBytes += next.utf8.count
        if let final = next.last { last = String(final) }
    }

    private func appendRaw(_ value: String) {
        let before = output.count
        append(value)
        if output.count > before, case .text(let text) = output[output.count - 1] {
            output[output.count - 1] = .raw(text)
        }
    }

    private func take(_ start: Int) -> String {
        guard start < output.count else { return "" }
        let chunks = output[start...]
        let value = chunks.map(\.string).joined()
        output.removeSubrange(start...)
        outputBytes -= value.utf8.count
        return value
    }

    private func quotePrefix() -> String {
        String(repeating: "> ", count: min(8, quoteDepth))
    }

    private func prefixQuote() {
        guard needsQuotePrefix, quoteDepth > 0, activeCell == nil else { return }
        append(quotePrefix())
        needsQuotePrefix = false
    }

    private func flushSpace() {
        guard pendingSpace else { return }
        if let marker = activeMarker, marker.index >= 0, output.count == marker.index + 1,
           last != " ", last != "\n" {
            if case .text(let value) = output[marker.index] {
                output[marker.index] = .text(" " + value)
            }
            outputBytes += 1
            marker.leadingSpace = true
            pendingSpace = false
            return
        }
        if !last.isEmpty, last != "\n", last != " " {
            append(" ")
        }
        pendingSpace = false
    }

    private func inline(_ value: String, open: Bool = false, content: Bool = false) {
        if open { flushSpace() }
        prefixQuote()
        if !pendingIndent.isEmpty {
            append(pendingIndent)
            pendingIndent = ""
        }
        if activeLink != nil, !linkOpen {
            append("[")
            linkOpen = true
        }
        append(value, content: content)
    }

    private func block() {
        if let link = activeLink, linkOpen {
            closeLink(link)
            linkOpen = false
        }
        pendingSpace = false
        append("\n\n")
        blockCount += 1
        needsQuotePrefix = quoteDepth > 0
        pendingIndent = activeItem?.indent ?? ""
    }

    private func suspendLink(_ frame: Frame) {
        guard let link = activeLink else { return }
        frame.suspendedLink = link
        block()
        activeLink = nil
        linkOpen = false
    }

    private func escapeTextPart(_ part: String) -> String {
        var escaped = ""
        let specials: Set<Character> = ["\\", "`", "*", "_", "[", "]", "<", ">", "|"]
        for character in part {
            if specials.contains(character) { escaped.append("\\") }
            if character == "~" { escaped.append("\\") }
            escaped.append(character)
        }
        if let first = escaped.first, first == "#" || first == "+" || first == "-" {
            escaped = "\\" + escaped
        }
        let characters = Array(escaped)
        var digits = 0
        while digits < characters.count, let value = characters[digits].unicodeScalars.first?.value,
              (48...57).contains(value) {
            digits += 1
        }
        if digits > 0, digits < characters.count, characters[digits] == "." {
            escaped = String(characters[0..<digits]) + "\\." + String(characters[(digits + 1)...])
        }
        return escaped
    }

    func onText(_ value: String) {
        if stopped {
            if fallbackSuppressedDepth == 0, fallbackOmittedDepth == 0 {
                text(value)
            }
            return
        }
        if stack.last?.suppressed == true { return }
        text(value)
    }

    private func text(_ value: String) {
        if let activeCode {
            activeCode.text += value
            return
        }
        let parts = splitWhitespace(value)
        for part in parts {
            if part.isEmpty { continue }
            if part.unicodeScalars.allSatisfy({ isTextWhitespace($0) }) {
                pendingSpace = true
                continue
            }
            inline(escapeTextPart(part), open: true, content: true)
        }
    }

    private func isTextWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\t" || scalar == "\n" || scalar == "\u{000C}" || scalar == "\r" || scalar == " "
    }

    private func splitWhitespace(_ value: String) -> [String] {
        var parts: [String] = []
        var current = String.UnicodeScalarView()
        var currentIsWhitespace: Bool?
        for scalar in value.unicodeScalars {
            let whitespace = isTextWhitespace(scalar)
            if let previous = currentIsWhitespace, previous != whitespace {
                parts.append(String(current))
                current = String.UnicodeScalarView()
            }
            current.append(scalar)
            currentIsWhitespace = whitespace
        }
        if !current.isEmpty { parts.append(String(current)) }
        return parts
    }

    private func destination(_ value: String) -> String {
        var result = ""
        var pendingSpace = false
        for character in value {
            if character == "\t" || character == "\n" || character == "\r" || character == " " {
                pendingSpace = true
                continue
            }
            if pendingSpace {
                result += "%20"
                pendingSpace = false
            }
            if character == "\\" || character == "(" || character == ")" {
                result.append("\\")
            }
            result.append(character)
        }
        if pendingSpace { result += "%20" }
        return result
    }

    private func linkTitle(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        var spaceCollapsed = ""
        var pending = false
        for scalar in value.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == " " {
                pending = true
            } else {
                if pending, !spaceCollapsed.isEmpty { spaceCollapsed.append(" ") }
                pending = false
                spaceCollapsed.unicodeScalars.append(scalar)
            }
        }
        let normalized = OpenCodeHTML.jsTrim(spaceCollapsed)
        var escaped = ""
        for character in normalized {
            if character == "\\" || character == "\"" { escaped.append("\\") }
            escaped.append(character)
        }
        return " \"\(escaped)\""
    }

    private func closeLink(_ link: LinkState) {
        append("](\(destination(link.href))\(linkTitle(link.title)))")
    }

    private func inlineMarker(_ name: String) -> String? {
        switch name {
        case "strong", "b": return "**"
        case "em", "i": return "*"
        case "s", "strike", "del": return "~~"
        default: return nil
        }
    }

    private func finishCode(_ code: CodeState) {
        if code.inline, code.text.isEmpty { return }
        var backticks = 0
        var tildes = 0
        var currentBackticks = 0
        var currentTildes = 0
        for character in code.text {
            currentBackticks = character == "`" ? currentBackticks + 1 : 0
            currentTildes = character == "~" ? currentTildes + 1 : 0
            backticks = max(backticks, currentBackticks)
            tildes = max(tildes, currentTildes)
        }
        if code.inline {
            let fence = String(repeating: "`", count: max(1, backticks + 1))
            flushSpace()
            prefixQuote()
            let available = max(0, Self.contentBytes - outputBytes - fence.length * 2)
            var payload = sliceBytes(code.text, bytes: available)
            while !payload.isEmpty {
                let leadingOrTrailing = (payload.hasPrefix(" ") || payload.hasPrefix("`")
                    || payload.hasSuffix(" ") || payload.hasSuffix("`"))
                let allSpaces = payload.allSatisfy { $0 == " " }
                let padding = leadingOrTrailing && !allSpaces ? " " : ""
                let bytes = payload.utf8.count
                if bytes + padding.count * 2 <= available {
                    appendRaw("\(fence)\(padding)\(payload)\(padding)\(fence)")
                    return
                }
                payload = sliceBytes(payload, bytes: bytes - 1)
            }
            return
        }
        if activeCell != nil {
            text(code.text)
            return
        }
        let marker = backticks <= tildes ? "`" : "~"
        let length = max(3, (marker == "`" ? backticks : tildes) + 1)
        let fence = String(repeating: marker, count: length)
        block()
        let prefix = "\(fence)\(code.language ?? "")\n"
        let quote = quoteDepth > 0 ? quotePrefix() : ""
        var payload = code.text
        while true {
            let candidate = "\(prefix)\(payload)\(payload.unicodeScalars.last == "\n" ? "" : "\n")\(fence)"
            let value = quote.isEmpty ? candidate : prefixLines(candidate, with: quote)
            let valueBytes = value.utf8.count
            if outputBytes + valueBytes <= Self.contentBytes {
                appendRaw(value)
                block()
                return
            }
            if payload.isEmpty { return }
            let excess = valueBytes - max(0, Self.contentBytes - outputBytes)
            payload = sliceBytes(
                payload,
                bytes: max(0, payload.utf8.count - Int(ceil(Double(excess))))
            )
        }
    }

    private func prefixLines(_ value: String, with quote: String) -> String {
        var result = quote
        for scalar in value.unicodeScalars {
            result.unicodeScalars.append(scalar)
            if scalar == "\n" || scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                result += quote
            }
        }
        return result
    }

    private func collapseWhitespace(_ value: String) -> String {
        var result = ""
        var pending = false
        for scalar in value.unicodeScalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == " " {
                pending = true
            } else {
                if pending { result.append(" ") }
                pending = false
                result.unicodeScalars.append(scalar)
            }
        }
        if pending { result.append(" ") }
        return result
    }

    private func trimASCIIWhitespace(_ value: String) -> String {
        OpenCodeHTML.jsTrim(value)
    }

    private func parseInt(_ value: String, default defaultValue: Int? = nil) -> Int? {
        let trimmed = OpenCodeHTML.jsTrim(value)
        guard !trimmed.isEmpty else { return defaultValue }
        var scalars = Array(trimmed.unicodeScalars)
        var sign = 1
        if scalars.first == "-" {
            sign = -1
            scalars.removeFirst()
        } else if scalars.first == "+" {
            scalars.removeFirst()
        }
        var radix = 10
        if scalars.count >= 2, scalars[0] == "0", scalars[1] == "x" || scalars[1] == "X" {
            radix = 16
            scalars.removeFirst(2)
        }
        func digitValue(_ scalar: Unicode.Scalar) -> Int? {
            switch scalar.value {
            case 48...57: return Int(scalar.value - 48)
            case 65...70 where radix == 16: return Int(scalar.value - 65 + 10)
            case 97...102 where radix == 16: return Int(scalar.value - 97 + 10)
            default: return nil
            }
        }
        var digits = 0
        var number = 0
        for scalar in scalars {
            guard let digit = digitValue(scalar) else { break }
            if number > (Int.max - digit) / radix {
                number = Int.max
            } else if number != Int.max {
                number = number * radix + digit
            }
            digits += 1
        }
        return digits > 0 ? sign * number : defaultValue
    }

    func openTag(_ name: String, _ attributes: [String: String]) {
        depth += 1
        if depth > 10_000 {
            if stack.last?.suppressed == true {
                if let visibleParent = stack.lastIndex(where: { !$0.suppressed }) {
                    fallbackSuppressedDepth = visibleParent + 2
                } else {
                    fallbackSuppressedDepth = 1
                }
            }
            activeCode = nil
            stopped = true
        }
        if stopped {
            if Self.omitted.contains(name) {
                fallbackOmittedDepth += 1
            } else {
                pendingSpace = true
            }
            return
        }
        let suppressed = (stack.last?.suppressed ?? false) || Self.omitted.contains(name)
        let frame = Frame(suppressed: suppressed)
        let hidden = attributes["hidden"] != nil
            || attributes["aria-hidden"]?.lowercased() == "true"
            || name == "head"
        let details = activeDetails
        if hidden || (details != nil && !details!.open && !details!.summary && name != "summary") {
            frame.suppressed = true
        }
        stack.append(frame)
        if frame.suppressed { return }

        if let activeCode, !activeCode.inline {
            if name == "br" { activeCode.text += "\n" }
            if name == "code", let rawClass = attributes["class"],
               let language = firstMatch(rawClass, pattern: "(?:language-|lang-)([^\\s]+)") {
                activeCode.language = language
            }
            return
        }
        if name == "details" {
            frame.details = DetailsState(open: attributes["open"] != nil, previous: activeDetails)
            activeDetails = frame.details
            block()
            return
        }
        if name == "summary" {
            if let details { details.summary = true }
            block()
            return
        }
        if name == "pre" {
            suspendLink(frame)
            frame.code = CodeState(inline: false)
            activeCode = frame.code
            return
        }
        if name == "code" {
            if activeCode?.inline == true { return }
            frame.code = CodeState(inline: true)
            activeCode = frame.code
            return
        }
        if name.count == 2, name.hasPrefix("h"), let level = name.last?.wholeNumberValue, (1...6).contains(level) {
            block()
            inline(String(repeating: "#", count: level) + " ")
            return
        }
        if Self.blocks.contains(name) {
            suspendLink(frame)
            if name == "p", last == " " { return }
            block()
            return
        }
        if name == "br" {
            pendingSpace = false
            inline("  \n")
            needsQuotePrefix = quoteDepth > 0
            return
        }
        if name == "hr" {
            block()
            inline("---")
            block()
            return
        }
        if let marker = inlineMarker(name) {
            inline(marker, open: true)
            frame.marker = Marker(index: output.count - 1, block: blockCount, previous: activeMarker)
            activeMarker = frame.marker
            return
        }
        if name == "a" {
            if activeLink != nil, let code = activeCode, code.inline {
                let parent = stack.last { candidate in
                    candidate.link === activeLink && candidate.linkCode === code
                }
                if let parent {
                    finishCode(code)
                    if linkOpen, let link = activeLink { closeLink(link) }
                    activeCode = parent.resumedCode
                    parent.link = nil
                    parent.linkCode = nil
                    activeLink = nil
                    linkOpen = false
                }
            }
            if let code = activeCode, code.inline {
                frame.resumedCode = code
                if !code.text.isEmpty { finishCode(code) }
                code.text = ""
                activeCode = nil
                let link = LinkState(href: attributes["href"] ?? "", title: attributes["title"])
                frame.link = link
                activeLink = link
                linkOpen = true
                inline("[", open: true)
                frame.linkCode = CodeState(inline: true)
                activeCode = frame.linkCode
                return
            }
            if let link = activeLink {
                if linkOpen { closeLink(link) }
                if let parent = stack.last(where: { $0.link === link }) {
                    parent.link = nil
                }
                activeLink = nil
                linkOpen = false
            }
            let link = LinkState(href: attributes["href"] ?? "", title: attributes["title"])
            frame.link = link
            activeLink = link
            linkOpen = true
            inline("[", open: true)
            return
        }
        if name == "img" {
            let rawAlt = attributes["alt"] ?? ""
            var alt = ""
            for character in rawAlt {
                if character == "\\" || character == "]" { alt.append("\\") }
                alt.append(character)
            }
            let close = "](\(destination(attributes["src"] ?? ""))\(linkTitle(attributes["title"])))"
            let open = "!["
            let available = Self.contentBytes - outputBytes - (open + close).utf8.count
            inline("\(open)\(sliceBytes(alt, bytes: max(0, available)))\(close)", open: true)
            return
        }
        if name == "blockquote" {
            suspendLink(frame)
            block()
            quoteDepth += 1
            needsQuotePrefix = true
            return
        }
        if name == "ul" || name == "ol" {
            suspendLink(frame)
            let start = parseInt(attributes["start"] ?? "1", default: 1) ?? 1
            frame.list = ListState(ordered: name == "ol", next: start, previous: activeList)
            activeList = frame.list
            block()
            return
        }
        if name == "li" {
            block()
            if activeList?.ordered == true, let value = parseInt(attributes["value"] ?? "") {
                activeList?.next = value
            }
            let marker: String
            if activeList?.ordered == true, let list = activeList {
                marker = "\(list.next)."
                if list.next < Int.max { list.next += 1 }
            } else {
                marker = "-"
            }
            let indentPrefix = String((activeItem?.indent ?? "").prefix(24))
            let prefix = "\(indentPrefix)\(marker) "
            frame.item = ItemState(indent: String(repeating: " ", count: prefix.count), previous: activeItem)
            activeItem = frame.item
            pendingIndent = ""
            inline(prefix)
            return
        }
        if name == "table" {
            suspendLink(frame)
            tableDepth += 1
            if tableDepth == 1 {
                block()
                frame.table = TableState(start: output.count, previous: activeTable)
                activeTable = frame.table
            } else {
                pendingSpace = true
            }
            return
        }
        if name == "tr" {
            if tableDepth != 1 {
                pendingSpace = true
                return
            }
            activeTable?.row = []
            return
        }
        if name == "th" || name == "td" {
            if tableDepth != 1 {
                pendingSpace = true
                return
            }
            let colspan = attributes["colspan"].map { !$0.isEmpty } ?? false
            let rowspan = attributes["rowspan"].map { !$0.isEmpty } ?? false
            if colspan || rowspan {
                activeTable?.fallback = true
            }
            frame.cell = CellState(start: output.count)
            activeCell = frame.cell
            return
        }
        if name == "caption" {
            frame.caption = CaptionState(start: output.count)
            return
        }
        if name == "dt" {
            block()
            inline("**")
            return
        }
        if name == "dd" {
            inline("\n: ")
            return
        }
    }

    func closeTag(_ name: String) {
        depth -= 1
        if stopped {
            if fallbackOmittedDepth > 0, Self.omitted.contains(name) {
                fallbackOmittedDepth -= 1
            }
            if fallbackSuppressedDepth > 0, depth < fallbackSuppressedDepth {
                fallbackSuppressedDepth = 0
            }
            return
        }
        guard let frame = stack.popLast(), !frame.suppressed else { return }
        if let linkCode = frame.linkCode {
            if activeLink !== frame.link || !linkOpen {
                frame.resumedCode?.text += linkCode.text
                activeCode = frame.resumedCode
                if activeLink === frame.link { activeLink = nil }
                linkOpen = false
                return
            }
            activeCode = nil
            finishCode(linkCode)
            if let link = frame.link, linkOpen { closeLink(link) }
            activeLink = nil
            linkOpen = false
            activeCode = frame.resumedCode
            return
        }
        if activeCode != nil, activeCode?.inline == false, frame.code == nil { return }
        if let code = frame.code {
            activeCode = nil
            finishCode(code)
            if let suspended = frame.suspendedLink { activeLink = suspended }
            return
        }
        if name == "summary" {
            activeDetails?.summary = false
            block()
            return
        }
        if name == "details" {
            activeDetails = frame.details?.previous
            block()
            return
        }
        if name == "dt" {
            inline("**")
            return
        }
        if name == "dd" {
            block()
            return
        }
        if let markerText = inlineMarker(name) {
            let trailingSpace = pendingSpace
            pendingSpace = false
            if let marker = frame.marker { activeMarker = marker.previous }
            if let marker = frame.marker,
               marker.block != blockCount || output.count == marker.index + 1 {
                if marker.index >= 0, marker.index < output.count {
                    output[marker.index] = .text("")
                }
                pendingSpace = trailingSpace || marker.leadingSpace
                return
            }
            inline(markerText)
            pendingSpace = trailingSpace || frame.marker?.leadingSpace == true
            return
        }
        if name == "a" {
            if let link = frame.link, activeLink === link || activeLink == nil {
                activeLink = link
                if linkOpen || (!last.isEmpty && last != "\n") {
                    closeLink(link)
                }
                linkOpen = false
                activeLink = nil
            }
            return
        }
        if (name.count == 2 && name.hasPrefix("h") && name.last?.wholeNumberValue.map { (1...6).contains($0) } == true)
            || Self.blocks.contains(name) {
            block()
            if let suspended = frame.suspendedLink { activeLink = suspended }
            return
        }
        if name == "blockquote" {
            quoteDepth -= 1
            block()
            if let suspended = frame.suspendedLink { activeLink = suspended }
            return
        }
        if name == "li" {
            activeItem = frame.item?.previous
            block()
            return
        }
        if name == "ul" || name == "ol" {
            activeList = frame.list?.previous
            block()
            if let suspended = frame.suspendedLink { activeLink = suspended }
            return
        }
        if (name == "th" || name == "td"), tableDepth == 1 {
            activeCell = nil
            if let cell = frame.cell {
                var value = take(cell.start)
                value = trimASCIIWhitespace(collapseWhitespace(value))
                value = escapeUnescapedPipes(value)
                activeTable?.row?.append(value)
            }
            return
        }
        if name == "tr" {
            if tableDepth != 1 { return }
            if let row = activeTable?.row {
                activeTable?.rows.append(row)
            }
            activeTable?.row = nil
            pendingSpace = true
            return
        }
        if name == "caption", let caption = frame.caption, let table = activeTable {
            table.caption = trimASCIIWhitespace(collapseWhitespace(take(caption.start)))
            return
        }
        if name == "table" {
            tableDepth -= 1
            if tableDepth == 0 {
                let table = frame.table
                activeTable = table?.previous
                if let table {
                    let loose = trimASCIIWhitespace(collapseWhitespace(take(table.start)))
                    let width = table.rows.first?.count ?? 0
                    let rectangular = width > 0 && table.rows.allSatisfy { $0.count == width }
                    if !loose.isEmpty {
                        append(loose)
                        block()
                    }
                    if let caption = table.caption {
                        append(caption)
                        block()
                    }
                    if !table.fallback, rectangular {
                        let prefix = "\(quoteDepth > 0 ? quotePrefix() : "")\(pendingIndent)"
                        pendingIndent = ""
                        append("\(prefix)| \(table.rows[0].joined(separator: " | ")) |\n\(prefix)|\(String(repeating: " --- |", count: width))")
                        for row in table.rows.dropFirst() {
                            append("\n\(prefix)| \(row.joined(separator: " | ")) |")
                        }
                    } else {
                        for (index, row) in table.rows.enumerated() {
                            if index > 0 { block() }
                            append(row.joined(separator: " | "))
                        }
                    }
                }
                block()
                if let suspended = frame.suspendedLink { activeLink = suspended }
                return
            }
            pendingSpace = true
        }
    }

    private func escapeUnescapedPipes(_ value: String) -> String {
        var result = ""
        var previous: Character?
        for character in value {
            if character == "|", previous != "\\" {
                result.append("\\")
            }
            result.append(character)
            previous = character
        }
        return result
    }

    private func firstMatch(_ value: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        guard let match = regex.firstMatch(in: value, range: range),
              match.numberOfRanges > 1,
              let group = Range(match.range(at: 1), in: value) else { return nil }
        return String(value[group])
    }

    func finish() -> String {
        var normalized: [String] = []
        var pendingText = ""
        func flushText() {
            guard !pendingText.isEmpty else { return }
            var text = pendingText
            text = replaceTrailingSpacesBeforeNewline(text)
            text = text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            let lines = text.components(separatedBy: "\n")
            var outputLines: [String] = []
            for (index, line) in lines.enumerated() {
                if !line.isEmpty {
                    outputLines.append(line)
                    continue
                }
                let before = index > 0 ? leadingQuotePrefix(lines[index - 1]) : nil
                let after = index + 1 < lines.count ? leadingQuotePrefix(lines[index + 1]) : nil
                if let before, let after, before != after {
                    let depth = min(before, after)
                    let replacement = String(repeating: "> ", count: depth)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    outputLines.append(replacement)
                } else {
                    outputLines.append(line)
                }
            }
            normalized.append(outputLines.joined(separator: "\n"))
            pendingText = ""
        }
        for chunk in output {
            switch chunk {
            case .raw(let value):
                flushText()
                normalized.append(value)
            case .text(let value):
                pendingText += value
            }
        }
        flushText()
        let joined = OpenCodeHTML.jsTrim(normalized.joined())
        return sliceBytes(joined, bytes: OpenCodeHTML.maxMarkdownBytes)
    }

    private func replaceTrailingSpacesBeforeNewline(_ value: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "[ \\t]+\\n") else { return value }
        let ns = value as NSString
        let matches = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
        var output = value
        for match in matches.reversed() {
            let replacement = ns.substring(with: match.range).hasPrefix("  ") ? "  \n" : "\n"
            if let range = Range(match.range, in: output) {
                output.replaceSubrange(range, with: replacement)
            }
        }
        return output
    }

    private func leadingQuotePrefix(_ line: String) -> Int? {
        var count = 0
        var index = line.startIndex
        while index < line.endIndex {
            let next = line.index(index, offsetBy: 1, limitedBy: line.endIndex)
            guard let next, line[index] == ">", next < line.endIndex, line[next] == " " else { break }
            count += 1
            index = line.index(next, offsetBy: 1)
        }
        return count > 0 ? count : nil
    }
}
