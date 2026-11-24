import SwiftUI

/// Renders one bundled markdown document — the privacy policy, the terms, or
/// the plain-language note on how a paper is marked.
///
/// Guideline 5.1.1(i) wants the policy reachable inside the app, not only on
/// the store listing, so these are read from the bundle rather than fetched.
/// The parser is deliberately tiny: headings, bullets, paragraphs. Anything
/// fancier (links, emphasis) is out of scope for three short documents, and a
/// real markdown library would be more dependency than this earns.
struct LegalDocumentView: View {
    let resource: String
    let title: String

    var body: some View {
        ScrollView {
            Group {
                if let markdown = Self.loadMarkdown(resource) {
                    document(Self.blocks(from: markdown))
                } else {
                    unavailable
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 26)
            .padding(.vertical, 28)
            .frame(maxWidth: .infinity)
        }
        .background(MAColor.surface)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Rendering

    @ViewBuilder
    private func document(_ blocks: [Block]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .title(let text):
                    Text(text)
                        .font(.maHeadlineLG)
                        .foregroundStyle(MAColor.onSurface)
                        .padding(.bottom, 2)
                case .heading(let text):
                    Text(text)
                        .font(.maHeadlineSM)
                        .foregroundStyle(MAColor.onSurface)
                        .padding(.top, 10)
                case .bullet(let text):
                    // HStack keeps the wrap hanging off the text, not the dot.
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .font(.maBodyMD)
                            .foregroundStyle(MAColor.onSurfaceVariant)
                        Text(text)
                            .font(.maBodyMD)
                            .foregroundStyle(MAColor.onSurfaceVariant)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .paragraph(let text):
                    Text(text)
                        .font(.maBodyMD)
                        .foregroundStyle(MAColor.onSurfaceVariant)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var unavailable: some View {
        Text("This document isn't available in this build.")
            .font(.maBodyMD)
            .foregroundStyle(MAColor.onSurfaceVariant)
    }

    // MARK: - Loading

    /// Missing resources are a build problem, not a crash: the row still opens
    /// and says so.
    private static func loadMarkdown(_ resource: String) -> String? {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Parsing

    private enum Block {
        case title(String)
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    /// Splits on blank lines into blocks. Consecutive non-empty lines join into
    /// one paragraph so hard-wrapped source reads as flowing text.
    private static func blocks(from markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: " ")))
            paragraph.removeAll()
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flushParagraph()
            } else if line.hasPrefix("## ") {
                flushParagraph()
                let text = String(line.dropFirst(3))
                if !text.isEmpty { blocks.append(.heading(text)) }
            } else if line.hasPrefix("# ") {
                flushParagraph()
                let text = String(line.dropFirst(2))
                if !text.isEmpty { blocks.append(.title(text)) }
            } else if line.hasPrefix("- ") {
                flushParagraph()
                let text = String(line.dropFirst(2))
                if !text.isEmpty { blocks.append(.bullet(text)) }
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph()
        return blocks
    }
}
