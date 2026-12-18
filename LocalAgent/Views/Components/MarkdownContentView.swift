import Foundation
import SwiftUI

enum InlineMarkdown {
    static func attributed(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let parsed = try? AttributedString(markdown: text, options: options) {
            return parsed
        }
        return AttributedString(text)
    }
}

/// Renders the model's Markdown as clean, native-looking blocks: headings,
/// paragraphs, lists, quotes, code and dividers.
struct MarkdownContentView: View {
    let markdown: String

    var body: some View {
        let blocks = MarkdownParser.parse(markdown)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlockView(block: blocks[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .heading(let level, let text):
            headingView(level: level, text: text)
        case .paragraph(let text):
            paragraphView(text)
        case .bulletList(let items):
            bulletListView(items)
        case .numberedList(let items):
            numberedListView(items)
        case .codeBlock(let language, let code):
            codeBlockView(language: language, code: code)
        case .quote(let text):
            quoteView(text)
        case .divider:
            Rectangle()
                .fill(Theme.separator.opacity(0.5))
                .frame(height: 0.5)
                .padding(.vertical, 3)
        }
    }

    private func headingView(level: Int, text: String) -> some View {
        let size: CGFloat
        switch level {
        case 1: size = 21
        case 2: size = 19
        case 3: size = 17
        default: size = 16
        }
        return Text(InlineMarkdown.attributed(text))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Theme.label)
            .padding(.top, 3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func paragraphView(_ text: String) -> some View {
        Text(InlineMarkdown.attributed(text))
            .font(.system(size: 16.5))
            .foregroundStyle(Theme.label)
            .lineSpacing(4)
            .tint(Theme.accent)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bulletListView(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•")
                        .font(.system(size: 16.5, weight: .medium))
                        .foregroundStyle(Theme.secondaryLabel)
                    Text(InlineMarkdown.attributed(items[index]))
                        .font(.system(size: 16.5))
                        .foregroundStyle(Theme.label)
                        .lineSpacing(3)
                        .tint(Theme.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func numberedListView(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundStyle(Theme.secondaryLabel)
                        .monospacedDigit()
                        .frame(minWidth: 18, alignment: .trailing)
                    Text(InlineMarkdown.attributed(items[index]))
                        .font(.system(size: 16.5))
                        .foregroundStyle(Theme.label)
                        .lineSpacing(3)
                        .tint(Theme.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func codeBlockView(language: String?, code: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.label)
                .textSelection(.enabled)
                .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.secondaryBackground)
        )
    }

    private func quoteView(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.separator)
                .frame(width: 3)
            Text(InlineMarkdown.attributed(text))
                .font(.system(size: 15.5))
                .foregroundStyle(Theme.secondaryLabel)
                .lineSpacing(3)
                .tint(Theme.accent)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 1)
    }
}
