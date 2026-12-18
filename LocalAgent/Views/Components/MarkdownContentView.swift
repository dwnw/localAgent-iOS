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

struct MarkdownContentView: View {
    let markdown: String

    var body: some View {
        let blocks = MarkdownParser.parse(markdown)
        VStack(alignment: .leading, spacing: 10) {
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
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 2)
        }
    }

    private func headingView(level: Int, text: String) -> some View {
        let attributed = InlineMarkdown.attributed(text)
        let size: CGFloat
        switch level {
        case 1: size = 23
        case 2: size = 20
        case 3: size = 18
        default: size = 16
        }
        return Text(attributed)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.textPrimary)
            .padding(.top, level <= 2 ? 4 : 2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func paragraphView(_ text: String) -> some View {
        Text(InlineMarkdown.attributed(text))
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(Theme.textPrimary)
            .lineSpacing(4)
            .tint(Theme.accent)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bulletListView(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text("•")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text(InlineMarkdown.attributed(items[index]))
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textPrimary)
                        .lineSpacing(3)
                        .tint(Theme.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.leading, 2)
    }

    private func numberedListView(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.accent)
                        .frame(minWidth: 20, alignment: .trailing)
                    Text(InlineMarkdown.attributed(items[index]))
                        .font(.system(size: 16))
                        .foregroundStyle(Theme.textPrimary)
                        .lineSpacing(3)
                        .tint(Theme.accent)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.leading, 2)
    }

    private func codeBlockView(language: String?, code: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let language, !language.isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 12)
                    .padding(.top, 9)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 13, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.surfaceAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.border, lineWidth: 1)
        )
    }

    private func quoteView(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Theme.accent.opacity(0.65))
                .frame(width: 3)
            Text(InlineMarkdown.attributed(text))
                .font(.system(size: 15))
                .italic()
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(3)
                .tint(Theme.accent)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }
}
