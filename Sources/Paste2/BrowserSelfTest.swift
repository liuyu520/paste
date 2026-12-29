import AppKit
import Network
import WebKit
import Paste2Core

/// Real HTTP/WebKit integration, confined to a hidden window and an ephemeral data store.
@MainActor
enum BrowserSelfTest {
    static func run(delegate: AppDelegate, directory: URL) async throws {
        let originalPresentation = delegate.presentWindow
        var presented: [ObjectIdentifier] = []
        delegate.presentWindow = { presented.append(ObjectIdentifier($0)) }
        defer { delegate.presentWindow = originalPresentation }
        let server = try BrowserTestServer()
        let baseURL = try await server.start()
        defer { server.stop() }
        let model = delegate.model
        let browserIndex = delegate.statusMenu.indexOfItem(withTarget: delegate, andAction: #selector(AppDelegate.showBrowserAction))
        guard browserIndex >= 0 else { throw SelfTest.Failure("browser menu missing") }
        delegate.statusMenu.performActionForItem(at: browserIndex)
        guard let controller = delegate.browserController, let window = controller.window, let content = window.contentView else {
            throw SelfTest.Failure("browser menu did not create the controller")
        }
        let browser = controller.model
        guard presented.count == 1, presented.last == ObjectIdentifier(window) else {
            throw SelfTest.Failure("browser menu bypassed shared window presentation")
        }
        defer { print("Browser final state: url=\(browser.url?.absoluteString ?? "nil"), loading=\(browser.isLoading), error=\(browser.error ?? "nil")") }
        // Choosing the shelf from Paste2's browser must not retain an earlier external paste target.
        delegate.rememberPasteTarget(front: NSWorkspace.shared.frontmostApplication, window: nil)
        delegate.rememberPasteTarget(front: NSRunningApplication.current, window: window)
        guard delegate.targetWindow === window, delegate.targetApplication == nil else { throw SelfTest.Failure("browser paste target was not captured") }
        delegate.rememberPasteTarget(front: NSRunningApplication.current, window: delegate.panel)
        guard delegate.targetWindow === window else { throw SelfTest.Failure("reopening the shelf lost the browser paste target") }
        delegate.rememberPasteTarget(front: nil, window: nil)
        guard !window.isVisible, !browser.webView.configuration.websiteDataStore.isPersistent,
              browser.url == nil, !browser.isLoading else { throw SelfTest.Failure("browser is not isolated and initially idle") }
        content.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        try SelfTest.render(content, to: directory.appendingPathComponent("browser-empty.png"))

        let stats = try await model.store.stats()
        // Exercise the shared action with a deliberately stale/truncated list index.
        let address = baseURL.appendingPathComponent("first").absoluteString + "?q=original#section"
        let board = NSPasteboard(name: .init("local.paste2.browser-test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.setString(address, forType: .init("public.url"))
        guard let draft = ClipboardReader.read(board, sourceName: "Browser test") else { throw SelfTest.Failure("URL fixture capture failed") }
        let id = try await model.store.capture(draft)
        guard var clip = try await model.store.clips().first(where: { $0.id == id }) else { throw SelfTest.Failure("URL fixture missing") }
        clip.text = baseURL.appendingPathComponent("truncated").absoluteString
        model.preview = clip
        await model.openInBrowser(clip).value
        try await wait("original URL action") { browser.title == "第一页 · Paste2 测试" && !browser.isLoading }
        guard delegate.browserController === controller, model.preview == nil,
              browser.webView.url?.absoluteString == address else { throw SelfTest.Failure("browser action did not use the full payload and existing window") }
        try await model.store.delete(id)
        guard try await model.store.stats().count == stats.count else { throw SelfTest.Failure("opening a URL changed clipboard history") }

        let originalURL = browser.url
        guard !browser.open("javascript:alert('unsafe')"), browser.url == originalURL, browser.error != nil else {
            throw SelfTest.Failure("invalid URL changed the current page")
        }
        browser.error = nil
        try await browser.webView.evaluateJavaScript("document.querySelector('#next').click()")
        try await wait("link navigation") { browser.title == "第二页 · Paste2 测试" && browser.canGoBack && !browser.isLoading }
        delegate.browserBackAction()
        try await wait("back") { browser.title == "第一页 · Paste2 测试" && browser.canGoForward && !browser.isLoading }
        delegate.browserForwardAction()
        try await wait("forward") { browser.title == "第二页 · Paste2 测试" && !browser.isLoading }

        browser.open(baseURL.appendingPathComponent("redirect").absoluteString)
        try await wait("redirect") { browser.url?.path == "/first" && browser.title == "第一页 · Paste2 测试" && !browser.isLoading }
        try await browser.webView.evaluateJavaScript("document.querySelector('#popup').click()")
        try await wait("target blank") { browser.url?.path == "/second" && browser.title == "第二页 · Paste2 测试" && !browser.isLoading }
        guard delegate.browserController === controller else { throw SelfTest.Failure("target blank replaced the browser") }

        let beforeReload = try await browser.webView.evaluateJavaScript("document.querySelector('#request').textContent") as? String
        delegate.browserReloadAction()
        try await wait("reload") {
            let request = try? await browser.webView.evaluateJavaScript("document.querySelector('#request').textContent") as? String
            return request != nil && request != beforeReload && !browser.isLoading
        }
        try await browser.webView.evaluateJavaScript("history.pushState({}, '', '/second?spa=1#updated')")
        try await wait("address after history pushState") { browser.address.hasSuffix("?spa=1#updated") }
        browser.isEditingAddress = true
        browser.address = "example.com/typing"
        try await browser.webView.evaluateJavaScript("history.replaceState({}, '', '/second?spa=2')")
        try await wait("SPA URL while editing") { browser.url?.query == "spa=2" }
        guard browser.address == "example.com/typing" else { throw SelfTest.Failure("page updates overwrote address editing") }
        browser.isEditingAddress = false

        browser.open(baseURL.appendingPathComponent("missing").absoluteString)
        try await wait("HTTP failure") { browser.error?.contains("404") == true && !browser.isLoading }
        browser.open(baseURL.appendingPathComponent("download").absoluteString)
        try await wait("unsupported download") { browser.error?.contains("下载") == true && !browser.isLoading }
        guard browser.url?.path == "/download", browser.address.hasSuffix("/download") else {
            throw SelfTest.Failure("download fallback lost its target: \(browser.url?.absoluteString ?? "nil")")
        }
        browser.open(baseURL.appendingPathComponent("disconnect").absoluteString)
        try await wait("network failure") { browser.error?.contains("网页加载失败") == true && !browser.isLoading }
        guard browser.url?.path == "/disconnect", browser.address.hasSuffix("/disconnect") else {
            throw SelfTest.Failure("network retry lost its target: \(browser.url?.absoluteString ?? "nil")")
        }
        browser.open(baseURL.appendingPathComponent("first").absoluteString)
        try await wait("failure recovery") { browser.title == "第一页 · Paste2 测试" && browser.error == nil && !browser.isLoading }

        // The default WebKit store and the user's browser profile are never used by this run.
        try await browser.webView.evaluateJavaScript("document.cookie = 'paste2Fixture=isolated; path=/'")
        let cookies = await browser.webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard cookies.contains(where: { $0.name == "paste2Fixture" }) else { throw SelfTest.Failure("test session cookie missing") }
        let otherStore = WKWebsiteDataStore.nonPersistent()
        let otherCookies = await otherStore.httpCookieStore.allCookies()
        guard !otherCookies.contains(where: { $0.name == "paste2Fixture" }) else { throw SelfTest.Failure("test sessions leaked cookies") }

        let presentationCount = presented.count
        delegate.statusMenu.performActionForItem(at: browserIndex)
        model.onOpenBrowser?(nil)
        guard delegate.browserController === controller, browser.url?.path == "/first", !window.isVisible,
              presented.count == presentationCount + 2, presented.allSatisfy({ $0 == ObjectIdentifier(window) }) else {
            throw SelfTest.Failure("reopening lost the page or displayed the test window")
        }
        for (name, appearance) in [("browser-light", NSAppearance.Name.aqua), ("browser-dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            content.needsLayout = true
            content.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            try SelfTest.render(content, to: directory.appendingPathComponent("\(name).png"))
        }
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = false
        let image = try await browser.webView.takeSnapshot(configuration: configuration)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { throw SelfTest.Failure("WebKit snapshot failed") }
        try png.write(to: directory.appendingPathComponent("browser-page.png"))
        browser.stop()
        window.close()
        guard model.error == nil else { throw SelfTest.Failure("browser action reported an application error") }
    }

    private static func wait(_ name: String, until condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            if try await condition() { print("Browser check passed: \(name)"); return }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw SelfTest.Failure("browser timed out: \(name)")
    }
}

private final class BrowserTestServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "local.paste2.browser-fixture")
    private var requestCount = 0
    private var startResolved = false // Accessed only on the listener's serial queue.

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.startResolved else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { return }
                    self.startResolved = true
                    continuation.resume(returning: URL(string: "http://127.0.0.1:\(port.rawValue)")!)
                case .failed(let error): self.startResolved = true; continuation.resume(throwing: error)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                connection.start(queue: self.queue)
                self.receive(connection, data: Data())
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, data: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] chunk, _, complete, error in
            guard let self, error == nil, let chunk, data.count < 65_536 else { connection.cancel(); return }
            let request = data + chunk
            guard let header = String(data: request, encoding: .utf8), header.contains("\r\n\r\n") else {
                if complete { connection.cancel() } else { self.receive(connection, data: request) }
                return
            }
            let target = header.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            if target.hasPrefix("/disconnect") { connection.cancel(); return }
            self.requestCount += 1
            let second = target.hasPrefix("/second")
            let title = second ? "第二页 · Paste2 测试" : "第一页 · Paste2 测试"
            let body = """
            <!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>\(title)</title>
            <style>:root{color-scheme:light dark}body{font:16px -apple-system,sans-serif;margin:0;padding:68px;color:light-dark(#24304b,#e6ecff);background:light-dark(#f6f8fc,#172033)}main{max-width:720px;margin:auto}small{color:#497eea}h1{font-size:42px;margin:18px 0}p{line-height:1.9}a{display:inline-block;margin:16px 18px 0 0;color:#3976ef}section{margin-top:42px;padding:24px;border:1px solid #8e9aaf66;border-radius:14px}</style>
            </head><body><main><small>PASTE2 / 本地浏览器验收</small><h1>网页，就在 Paste2 中。</h1>
            <p>这是独立测试会话中的本地页面。使用真实 WebKit 验证链接跳转、前进后退与页面刷新。</p>
            <a id="next" href="/second">打开第二页 →</a><a id="popup" href="/second" target="_blank">新窗口链接 →</a>
            <section><strong>\(title)</strong><p>地址栏保留完整路径、查询参数与片段。<br>测试会话使用临时 Cookie，不接管日常浏览器。</p><span id="request">\(self.requestCount)</span></section>
            </main></body></html>
            """
            let bytes = Data(body.utf8)
            let status = target.hasPrefix("/redirect") ? "302 Found" : target.hasPrefix("/missing") ? "404 Not Found" : "200 OK"
            let type = target.hasPrefix("/download") ? "application/octet-stream" : "text/html; charset=utf-8"
            let location = target.hasPrefix("/redirect") ? "Location: /first\r\n" : ""
            let disposition = target.hasPrefix("/download") ? "Content-Disposition: attachment; filename=fixture.bin\r\n" : ""
            let response = Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(bytes.count)\r\nCache-Control: no-store\r\n\(location)\(disposition)Connection: close\r\n\r\n".utf8) + bytes
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
