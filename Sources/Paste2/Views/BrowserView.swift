import SwiftUI
import WebKit

struct BrowserView: View {
    @ObservedObject var model: BrowserModel
    @FocusState private var editingAddress: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                IconButton(symbol: "chevron.left", help: "后退（⌘[）") { model.goBack() }.disabled(!model.canGoBack)
                IconButton(symbol: "chevron.right", help: "前进（⌘]）") { model.goForward() }.disabled(!model.canGoForward)
                IconButton(symbol: model.isLoading ? "xmark" : "arrow.clockwise", help: model.isLoading ? "停止加载" : "刷新（⌘R）") {
                    model.isLoading ? model.stop() : model.reload()
                }.disabled(model.url == nil)
                HStack(spacing: 8) {
                    Image(systemName: model.url?.scheme == "https" ? "lock" : "globe").foregroundStyle(.secondary)
                    TextField("输入网址，例如 example.com", text: $model.address)
                        .textFieldStyle(.plain).focused($editingAddress).accessibilityLabel("网址")
                        .onSubmit { if model.open(model.address) { editingAddress = false } }
                    Button { if model.open(model.address) { editingAddress = false } } label: { Image(systemName: "arrow.right") }
                        .buttonStyle(.plain).help("打开网址").accessibilityLabel("打开网址")
                }.padding(.horizontal, 12).frame(height: 34)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.10)))
                IconButton(symbol: "arrow.up.forward.square", help: "在系统浏览器中打开") { model.openInDefaultBrowser() }
                    .disabled(model.url == nil)
            }.padding(.horizontal, 14).padding(.vertical, 10)
            ZStack(alignment: .leading) {
                Color.primary.opacity(0.08)
                if model.isLoading {
                    GeometryReader { geometry in
                        Palette.accent.frame(width: geometry.size.width * max(0.03, model.progress))
                    }
                }
            }.frame(height: 2)
            if let error = model.error {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.system(size: 12)).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button("重试") { model.reload() }.disabled(model.url == nil)
                    IconButton(symbol: "xmark", help: "关闭提示") { model.error = nil }
                }.padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
            }
            ZStack {
                BrowserWebView(webView: model.webView)
                if model.url == nil {
                    VStack(spacing: 16) {
                        Image(systemName: "globe").font(.system(size: 48, weight: .light)).foregroundStyle(Palette.accent)
                        Text("打开一个网页").font(.system(size: 23, weight: .semibold))
                        Text("在上方输入网址，或从剪贴板链接卡片中选择「在内置浏览器打开」。")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                        Button("输入网址（⌘L）") { editingAddress = true }.buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .textBackgroundColor))
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(Palette.accent)
        .onAppear { editingAddress = model.url == nil }
        .onChange(of: model.focusAddressToken) { _, _ in
            editingAddress = true
            DispatchQueue.main.async {
                if let editor = model.webView.window?.firstResponder as? NSTextView, editor.isFieldEditor { editor.selectAll(nil) }
            }
        }
        .onChange(of: editingAddress) { _, value in model.isEditingAddress = value }
        .onChange(of: model.isEditingAddress) { _, value in editingAddress = value }
    }
}

private struct BrowserWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
