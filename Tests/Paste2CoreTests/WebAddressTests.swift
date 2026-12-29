import Foundation
import Testing
@testable import Paste2Core

@Suite struct WebAddressTests {
    @Test func explicitWebAddressesPreservePathsQueriesAndFragments() {
        let input = " \nHTTPS://example.com/a%20b?q=%E4%B8%AD%E6%96%87&x=1#part\t "
        #expect(WebAddress.url(from: input)?.absoluteString == "https://example.com/a%20b?q=%E4%B8%AD%E6%96%87&x=1#part")
        #expect(WebAddress.url(from: "http://intranet:8080/page")?.host == "intranet")
        #expect(WebAddress.url(from: "https://例子.测试/中文") != nil)
    }

    @Test func implicitAddressesUseHTTPSAndLoopbackUsesHTTP() {
        #expect(WebAddress.url(from: "example.com/docs")?.absoluteString == "https://example.com/docs")
        #expect(WebAddress.url(from: "//example.com/docs")?.absoluteString == "https://example.com/docs")
        #expect(WebAddress.url(from: "localhost:8080/page")?.absoluteString == "http://localhost:8080/page")
        #expect(WebAddress.url(from: "127.0.0.1:3000")?.scheme == "http")
        #expect(WebAddress.url(from: "[::1]:8080/")?.absoluteString == "http://[::1]:8080/")
        #expect(WebAddress.url(from: "192.168.1.2:8080")?.scheme == "https")
    }

    @Test(arguments: ["", "notes", "look at example.com", "https://example.com\nprivate",
                      "https://", "http:///path", "http://.", "file:///etc/passwd", "javascript:alert(1)",
                      "data:text/html,hi", "mailto:person@example.com", "ftp://example.com", "about:blank",
                      "https://user:password@example.com", "example.com:bad", "https://example.com:65536",
                      "https://example.com:0", "https://example.com\\@evil.com", "/tmp/example.com", "https://example.com\u{0}"])
    func invalidOrNonWebInputIsRejected(_ input: String) {
        #expect(WebAddress.url(from: input) == nil)
    }

    @Test func navigationRequiresAnExplicitWebScheme() throws {
        #expect(WebAddress.isWebURL(try #require(URL(string: "https://example.com"))))
        #expect(!WebAddress.isWebURL(try #require(URL(string: "example.com"))))
        #expect(!WebAddress.isWebURL(try #require(URL(string: "file:///tmp/page.html"))))
        // Existing clipboard classification still recognizes non-browser links for copying.
        #expect(ClipKind.classify(text: "mailto:person@example.com") == .link)
    }
}
