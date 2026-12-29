// Adapted from Pico / floattrans (MIT), commit b7739761367758f431513c6520d2c905b5e5db29.
// See THIRD_PARTY_NOTICES.md for attribution and license.
import SwiftUI
import Paste2Core

extension MarkdownCard {
    static func inline(
        _ text: String, fontSize: CGFloat, accentColor: Color, weight: Font.Weight = .medium
    ) -> AttributedString {
        let base = Font.system(size: fontSize, weight: weight)
        let accent = accentColor
        if var parsed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            // 先收集 run 信息再逐段赋属性（边遍历边改会失效）
            let runInfos = parsed.runs.map { run in
                (range: run.range, intent: run.inlinePresentationIntent, hasLink: run.link != nil)
            }
            for info in runInfos {
                var font = base
                if let intent = info.intent {
                    if intent.contains(.code) { font = font.monospaced() }
                    if intent.contains(.stronglyEmphasized) { font = font.bold() }
                    if intent.contains(.emphasized) { font = font.italic() }
                }
                parsed[info.range].swiftUI.font = font
                if let intent = info.intent, intent.contains(.strikethrough) {
                    parsed[info.range].swiftUI.strikethroughStyle = .single
                }
                if info.hasLink {
                    // 链接只留样式：剥掉可点击属性，避免误触打开陌生网页
                    parsed[info.range].link = nil
                    parsed[info.range].swiftUI.underlineStyle = .single
                    parsed[info.range].swiftUI.foregroundColor = accent
                }
            }
            return parsed
        }
        var plain = AttributedString(text)
        plain.swiftUI.font = base
        return plain
    }

}

/// 渲染视图：Markdown 按块排版；非 Markdown 文本与旧行为完全一致
/// （单段 Text，字号/主题由外部环境与参数控制）。
struct MarkdownCardBodyView: View {
    let text: String
    let fontSize: CGFloat
    let accentColor: Color

    var body: some View {
        let document = MarkdownCard.parse(text)
        if document.isMarkdown {
            VStack(alignment: .leading, spacing: fontSize * 0.55) {
                ForEach(Array(document.blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
        } else {
            plainBody(text)
        }
    }

    @ViewBuilder private func blockView(_ block: MarkdownCard.Block) -> some View {
        switch block {
        case .heading(let level, let content):
            Text(MarkdownCard.inline(
                content, fontSize: headingFontSize(level), accentColor: accentColor, weight: .bold))
                .foregroundStyle(.primary)
        case .paragraph(let content):
            Text(MarkdownCard.inline(content, fontSize: fontSize, accentColor: accentColor))
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let items):
            VStack(alignment: .leading, spacing: fontSize * 0.35) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: fontSize * 0.4) {
                        Text("•").font(.system(size: fontSize, weight: .medium))
                        Text(MarkdownCard.inline(item.text, fontSize: fontSize, accentColor: accentColor))
                            .font(.system(size: fontSize, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.indent) * fontSize * 0.3)
                }
            }
        case .ordered(let items):
            VStack(alignment: .leading, spacing: fontSize * 0.35) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .top, spacing: fontSize * 0.4) {
                        Text("\(item.number).")
                            .font(.system(size: fontSize, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(MarkdownCard.inline(item.text, fontSize: fontSize, accentColor: accentColor))
                            .font(.system(size: fontSize, weight: .medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case .code(let code):
            Text(code)
                .font(.system(size: max(10, fontSize - 1), weight: .regular, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .quote(let content):
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accentColor.opacity(0.55))
                    .frame(width: 3)
                Text(MarkdownCard.inline(content, fontSize: fontSize, accentColor: accentColor))
                    .font(.system(size: fontSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .divider:
            Divider()
        }
    }

    private func headingFontSize(_ level: Int) -> CGFloat {
        let scales = [1.5, 1.35, 1.2, 1.1, 1.0, 1.0]
        let index = min(max(level - 1, 0), scales.count - 1)
        return fontSize * scales[index]
    }

    private func plainBody(_ content: String) -> some View {
        Text(content)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.leading)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Rendering never replaces the stored payload or the copy action in PreviewView.
struct TextContentPreview: View {
    let text: String
    let kind: ClipKind
    @Binding var rendered: Bool
    @State private var isMarkdown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isMarkdown {
                Picker("显示方式", selection: $rendered) {
                    Text("预览").tag(true)
                    Text("原文").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
                    .accessibilityIdentifier("markdown-preview-mode")
            }
            ScrollView {
                Group {
                    if isMarkdown && rendered {
                        MarkdownCardBodyView(text: text, fontSize: 13, accentColor: Palette.accent)
                    } else {
                        Text(text).font(.system(size: 13, design: kind == .code ? .monospaced : .default))
                    }
                }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(16)
            }.background(.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        }.task(id: text) {
            // Keep very large clips responsive; the raw view and original copy remain available.
            isMarkdown = kind != .file && text.utf8.count <= 200_000 && MarkdownCard.parse(text).isMarkdown
        }
    }
}
