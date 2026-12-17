import Foundation
import SwiftUI

struct DeskMessageText: View {
    let message: ChatMessage
    var compact = false

    var body: some View {
        Group {
            if message.isStreaming || message.text.utf8.count > 60_000 {
                Text(verbatim: message.text.isEmpty ? "正在回复…" : message.text)
                    .lineSpacing(5)
            } else {
                DeskFormattedText(text: message.text, compact: compact).equatable()
            }
        }
        .font(.system(size: compact ? 13.5 : 15))
        .foregroundStyle(compact ? DeskPalette.soft : DeskPalette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
                return .discarded
            }
            return .systemAction
        })
    }
}

private struct DeskFormattedText: View, Equatable {
    let text: String
    let compact: Bool

    private enum Block {
        case text(String, heading: Bool)
        case code(String, language: String)
    }

    private var blocks: [Block] {
        var blocks = [Block]()
        var lines = [String]()
        var language: String?
        let boundary = String(repeating: "\u{60}", count: 3)
        func flush() {
            guard !lines.isEmpty else { return }
            let body = lines.joined(separator: "\n")
            if let language {
                blocks.append(.code(body, language: language))
            } else {
                blocks.append(.text(body, heading: false))
            }
            lines.removeAll(keepingCapacity: true)
        }
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix(boundary) {
                flush()
                language = language == nil ? String(line.dropFirst(3)).trimmed : nil
            } else if language != nil {
                lines.append(line)
            } else if line.trimmed.isEmpty {
                flush()
            } else if let title = ["# ", "## ", "### ", "#### "].first(where: { line.hasPrefix($0) }) {
                flush()
                blocks.append(.text(String(line.dropFirst(title.count)), heading: true))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                lines.append("•  " + line.dropFirst(2))
            } else {
                lines.append(line)
            }
        }
        flush()
        return blocks
    }

    private func inline(_ value: String) -> Text {
        if value.contains(where: { "*_[~\u{60}".contains($0) }),
           let parsed = try? AttributedString(markdown: value, options: .init(
            interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) {
            return Text(parsed)
        }
        return Text(verbatim: value)
    }

    var body: some View {
        let parts = blocks
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let value, let heading):
                    let lead = index == 0 && parts.count > 1 && value.count < 62 && !compact
                    inline(value)
                        .fontWeight(heading || lead ? .semibold : .regular)
                        .lineSpacing(compact ? 4.5 : 6)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let code, let language):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(language.isEmpty ? "代码" : language)
                                .font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer()
                            Button { deskCopy(code) } label: {
                                Label("复制", systemImage: "doc.on.doc").font(.system(size: 12))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundStyle(DeskPalette.soft)
                        ScrollView(.horizontal) {
                            Text(verbatim: code)
                                .font(.system(size: 13, design: .monospaced))
                                .lineSpacing(4)
                                .fixedSize()
                        }
                    }
                    .padding(12)
                    .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}
