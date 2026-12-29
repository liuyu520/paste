import SwiftUI
import Paste2Core

struct ImageTextView: View {
    let title: String
    let recognize: (Bool) async throws -> String
    let onCopy: (String) -> Bool
    let onClose: () -> Void
    @State private var text = ""
    @State private var loading = true
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("提取图片文字", systemImage: "text.viewfinder").font(.system(size: 20, weight: .semibold))
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            if loading {
                ProgressView("正在本机识别…").frame(maxWidth: .infinity).frame(height: 300)
            } else {
                TextEditor(text: $text).font(.system(size: 13, design: .monospaced)).padding(8)
                    .frame(height: 300).background(.background, in: RoundedRectangle(cornerRadius: 8))
                if text.isEmpty && error == nil { Text("未识别到文字，可重新识别或换一张更清晰的图片。").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            if let error { Text(error).font(.system(size: 11)).foregroundStyle(.red) }
            Text("在本机处理，不发送到识别服务。可检查和修改结果后复制；原图保持不变。")
                .font(.system(size: 10)).foregroundStyle(.secondary)
            HStack {
                Button("重新识别") { attempt += 1 }.disabled(loading)
                Spacer()
                Button("关闭", action: onClose).keyboardShortcut(.cancelAction)
                Button("复制文字") {
                    if onCopy(text) { onClose() }
                    else { error = "文字复制失败，请重试。" }
                }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(loading || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("copy-image-text")
            }
        }.padding(24).frame(width: 600).background(Color(nsColor: .windowBackgroundColor)).tint(Palette.accent)
        .task(id: attempt) {
            loading = true; error = nil
            do { text = try await recognize(attempt > 0) }
            catch is CancellationError {} catch { self.error = error.localizedDescription }
            loading = false
        }
    }
}
