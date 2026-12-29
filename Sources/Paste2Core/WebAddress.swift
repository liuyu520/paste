import Foundation

/// Shared by browser navigation and clipboard actions; never interprets input as a search or script.
public enum WebAddress {
    public static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains("\\"),
              !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { return nil }

        let candidate: String
        if text.hasPrefix("//") {
            candidate = "https:" + text
        } else if text.lowercased().hasPrefix("https://") || text.lowercased().hasPrefix("http://") {
            candidate = text
        } else {
            guard !text.contains("://"), !text.hasPrefix("/"),
                  let authority = text.split(separator: "/", maxSplits: 1).first?.split(separator: "?", maxSplits: 1).first?.split(separator: "#", maxSplits: 1).first,
                  authority.contains(".") || authority.hasPrefix("localhost:") || authority == "localhost" || authority.hasPrefix("[") else { return nil }
            let local = authority == "localhost" || authority.hasPrefix("localhost:") || authority.hasPrefix("127.") || authority.hasPrefix("[::1]")
            candidate = (local ? "http://" : "https://") + text
        }

        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = components.host, !host.isEmpty, host != ".", !host.contains("%"),
              components.user == nil, components.password == nil,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        components.scheme = scheme
        return components.url
    }

    public static func isWebURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return self.url(from: url.absoluteString) != nil
    }
}
