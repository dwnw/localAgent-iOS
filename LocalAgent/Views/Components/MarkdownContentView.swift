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
        case .table(let headers, let rows, let alignments):
            tableView(headers: headers, rows: rows, alignments: alignments)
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

    private func tableView(
        headers: [String],
        rows: [[String]],
        alignments: [MarkdownColumnAlignment]
    ) -> some View {
        let columnCount = max(headers.count, rows.map(\.count).max() ?? 0)
        let widths = tableColumnWidths(headers: headers, rows: rows, columnCount: columnCount)
        return ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(0..<columnCount, id: \.self) { column in
                        tableCell(
                            text: column < headers.count ? headers[column] : "",
                            width: widths[column],
                            alignment: columnAlignment(at: column, alignments: alignments),
                            isHeader: true,
                            rowIndex: 0
                        )
                    }
                }
                ForEach(rows.indices, id: \.self) { rowIndex in
                    GridRow {
                        ForEach(0..<columnCount, id: \.self) { column in
                            tableCell(
                                text: column < rows[rowIndex].count ? rows[rowIndex][column] : "",
                                width: widths[column],
                                alignment: columnAlignment(at: column, alignments: alignments),
                                isHeader: false,
                                rowIndex: rowIndex + 1
                            )
                        }
                    }
                }
            }
            .background(Theme.background)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Theme.separator.opacity(0.45), lineWidth: 0.6)
            )
            .padding(.vertical, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tableColumnWidths(
        headers: [String],
        rows: [[String]],
        columnCount: Int
    ) -> [CGFloat] {
        guard columnCount > 0 else { return [] }
        return (0..<columnCount).map { column in
            var longest = column < headers.count ? headers[column].count : 0
            for row in rows where column < row.count {
                longest = max(longest, row[column].count)
            }
            let clamped = min(max(longest, 7), 34)
            return CGFloat(clamped) * 7.2 + 22
        }
    }

    private func columnAlignment(
        at index: Int,
        alignments: [MarkdownColumnAlignment]
    ) -> MarkdownColumnAlignment {
        index < alignments.count ? alignments[index] : .left
    }

    private func tableCell(
        text: String,
        width: CGFloat,
        alignment: MarkdownColumnAlignment,
        isHeader: Bool,
        rowIndex: Int
    ) -> some View {
        let frameAlignment: Alignment
        switch alignment {
        case .left: frameAlignment = .leading
        case .center: frameAlignment = .center
        case .right: frameAlignment = .trailing
        }
        let background: Color
        if isHeader {
            background = Theme.secondaryBackground
        } else {
            background = rowIndex.isMultiple(of: 2)
                ? Theme.background
                : Theme.fill.opacity(0.22)
        }
        return Text(InlineMarkdown.attributed(text))
            .font(.system(size: isHeader ? 13.5 : 13.5, weight: isHeader ? .semibold : .regular))
            .foregroundStyle(Theme.label)
            .multilineTextAlignment(textAlignment(alignment))
            .tint(Theme.accent)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: frameAlignment)
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
            .textSelection(.enabled)
            .background(background)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(Theme.separator.opacity(isHeader ? 0.7 : 0.3))
                    .frame(height: 0.5)
            }
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(Theme.separator.opacity(0.25))
                    .frame(width: 0.5)
            }
    }

    private func textAlignment(_ alignment: MarkdownColumnAlignment) -> TextAlignment {
        switch alignment {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}
