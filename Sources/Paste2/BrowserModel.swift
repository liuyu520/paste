import AppKit
import Combine
import WebKit
import Paste2Core

/// One WebKit session shared by every browser entry point. Clipboard rendering never loads a page.
@MainActor
final class BrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    @Published var address = ""
    @Published private(set) var url: URL?
    @Published private(set) var title = "浏览器"
    @Published private(set) var isLoading = false
    @Published private(set) var progress = 0.0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published var error: String?
    @Published var focusAddressToken = 0
    @Published var isEditingAddress = false
    private var observations: [NSKeyValueObservation] = []
    private var navigation: WKNavigation?
    private var rejectedNavigation: WKNavigation?
    private var navigationFailed = false

    init(dataStore: WKWebsiteDataStore) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // WebKit owns navigation history, cookies and loading; do not duplicate them in the clipboard store.
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate(addressChanged: true) },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate() },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate() },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate() },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate() },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in self?.scheduleUpdate() }
        ]
    }

    @discardableResult
    func open(_ address: String) -> Bool {
        guard let url = WebAddress.url(from: address) else {
            error = "请输入有效的 HTTP 或 HTTPS 网址，例如 example.com 或 http://localhost:8080。"
            return false
        }
        load(URLRequest(url: url))
        return true
    }

    private func load(_ request: URLRequest) {
        error = nil
        rejectedNavigation = nil
        navigationFailed = false
        isEditingAddress = false
        url = request.url
        address = request.url?.absoluteString ?? ""
        navigation = webView.load(request)
    }

    func goBack() { if webView.canGoBack { error = nil; navigation = webView.goBack() } }
    func goForward() { if webView.canGoForward { error = nil; navigation = webView.goForward() } }
    func reload() {
        guard let url else { return }
        error = nil
        if webView.url == url { navigation = webView.reload() }
        else { load(URLRequest(url: url)) }
    }
    func stop() { webView.stopLoading(); updateState() }
    func focusAddress() { focusAddressToken += 1 }

    func openInDefaultBrowser() {
        guard let url, WebAddress.isWebURL(url) else { return }
        if !NSWorkspace.shared.open(url) { error = "无法打开系统浏览器。" }
    }

    private nonisolated func scheduleUpdate(addressChanged: Bool = false) {
        Task { @MainActor [weak self] in
            if addressChanged { self?.updateAddress() } else { self?.updateState() }
        }
    }

    private func updateState() {
        isLoading = webView.isLoading
        progress = webView.estimatedProgress
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        title = webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? url?.host ?? "浏览器"
    }

    private func updateAddress() {
        // WebKit restores its last committed URL after a cancelled/failed provisional load.
        // Keep the attempted destination available for Retry and Open in Default Browser.
        if rejectedNavigation == nil, !navigationFailed, let current = webView.url, WebAddress.isWebURL(current) {
            url = current
            if !isEditingAddress { address = current.absoluteString }
        }
        updateState()
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        self.navigation = navigation
        rejectedNavigation = nil
        navigationFailed = false
        error = nil
        updateAddress()
    }
    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) { updateAddress() }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { updateAddress() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateAddress() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(navigation, error: error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(navigation, error: error) }

    private func failed(_ failedNavigation: WKNavigation?, error: Error) {
        defer { updateState() }
        guard (error as NSError).code != NSURLErrorCancelled,
              failedNavigation == nil || navigation == nil || failedNavigation === navigation else { return }
        // WebKit reports a policy-interrupted load after our own download/scheme rejection.
        if let failedNavigation, failedNavigation === rejectedNavigation { return }
        navigationFailed = true
        if let target = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL, WebAddress.isWebURL(target) {
            url = target
            if !isEditingAddress { address = target.absoluteString }
        }
        self.error = "网页加载失败：\(error.localizedDescription)"
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        error = "网页进程已结束，请点击刷新重新加载。"
        updateState()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.request.url else { decisionHandler(.cancel); return }
        // Web content can use inline frames, but must not launch apps or open local files.
        let inlineFrame = action.targetFrame?.isMainFrame == false
            && ["about", "data", "blob"].contains(target.scheme?.lowercased() ?? "")
        guard WebAddress.isWebURL(target) || inlineFrame else {
            if action.targetFrame?.isMainFrame != false {
                error = "内置浏览器仅支持 HTTP 和 HTTPS 网页。"
                rejectedNavigation = navigation
            }
            decisionHandler(.cancel); return
        }
        if action.targetFrame == nil {
            // Follow target=_blank links in the same reusable window, preserving the original request.
            decisionHandler(.cancel)
            load(action.request)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let http = response.response as? HTTPURLResponse
        let attachment = http?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        guard response.canShowMIMEType && !attachment else {
            if response.isForMainFrame {
                error = "此内容需要下载，请点击右上角按钮在系统浏览器中打开。"
                rejectedNavigation = navigation
                if let target = response.response.url {
                    url = target
                    if !isEditingAddress { address = target.absoluteString }
                }
            }
            decisionHandler(.cancel); return
        }
        if response.isForMainFrame, let http, http.statusCode >= 400 {
            error = "网站返回 HTTP \(http.statusCode)，可以刷新重试。"
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, let url = action.request.url, WebAddress.isWebURL(url) { load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        dialog(message, host: frame.request.url?.host, buttons: ["好"]) { _, _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        dialog(message, host: frame.request.url?.host, buttons: ["确定", "取消"]) { accepted, _ in completionHandler(accepted) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        dialog(prompt, host: frame.request.url?.host, buttons: ["确定", "取消"], text: defaultText ?? "") { accepted, value in
            completionHandler(accepted ? value : nil)
        }
    }

    private func dialog(_ message: String, host: String?, buttons: [String], text: String? = nil,
                        completion: @escaping (Bool, String?) -> Void) {
        guard let window = webView.window, window.isVisible else { completion(false, nil); return }
        let alert = NSAlert()
        alert.messageText = host ?? "网页提示"
        alert.informativeText = message
        buttons.forEach { alert.addButton(withTitle: $0) }
        let field = text.map { NSTextField(string: $0) }
        if let field { field.frame.size = NSSize(width: 320, height: 24); alert.accessoryView = field }
        alert.beginSheetModal(for: window) { response in completion(response == .alertFirstButtonReturn, field?.stringValue) }
    }
}
