import Foundation
import Testing
@testable import Paste2Core

@Suite struct FolderLocationTests {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("paste2-folders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func opened(_ resolution: FolderLocations.Resolution) throws -> [String] {
        guard case .open(let urls) = resolution else {
            Issue.record("expected folders, got \(resolution)")
            return []
        }
        return urls.map { $0.resolvingSymlinksInPath().path }
    }

    private func same(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    @Test func directoryOpensItselfAndFileOpensItsParent() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("项目", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("笔记.txt")
        try Data("内容".utf8).write(to: file)

        #expect(try opened(FolderLocations.resolve(fileURLs: [folder], text: "")) == [same(folder)])
        #expect(try opened(FolderLocations.resolve(fileURLs: [file], text: "")) == [same(folder)])
        #expect(try opened(FolderLocations.resolve(fileURLs: [folder, file], text: "忽略这段列表文本")) == [same(folder)])
    }

    @Test func deletedFileReferenceOpensParentButTypedMissingPathDoesNot() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let missing = parent.appendingPathComponent("gone.txt")

        #expect(try opened(FolderLocations.resolve(fileURLs: [missing], text: "")) == [same(parent)])
        #expect(FolderLocations.resolve(fileURLs: [], text: missing.path) == .missing)
        #expect(FolderLocations.resolve(fileURLs: [], text: "请打开 \(parent.path)") == .missing)
        #expect(!FolderLocations.canOffer(kind: .text, text: "请打开 \(parent.path)"))
    }

    @Test func textAcceptsQuotedTildeAndFileURLsOnlyWhenTheyExist() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("我的 文件夹", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a b.txt")
        try Data("x".utf8).write(to: file)
        let home = FileManager.default.homeDirectoryForCurrentUser

        #expect(try opened(FolderLocations.resolve(fileURLs: [], text: "\"\(file.path)\"")) == [same(folder)])
        #expect(try opened(FolderLocations.resolve(fileURLs: [], text: file.absoluteString)) == [same(folder)])
        #expect(try opened(FolderLocations.resolve(fileURLs: [], text: "~")) == [same(home)])
        #expect(FolderLocations.resolve(fileURLs: [], text: "https://example.com") == .missing)
        #expect(FolderLocations.resolve(fileURLs: [], text: "file://example.com/tmp") == .missing)
        #expect(FolderLocations.resolve(fileURLs: [], text: "notes") == .missing)
        let mixed = "\(file.path)\n\(parentPath(root))/missing.txt"
        #expect(FolderLocations.resolve(fileURLs: [], text: mixed) == .missing)
    }

    @Test func symlinkDirectoryStaysOnTheLinkAndDuplicateParentsCollapse() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target", isDirectory: true)
        let link = root.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let first = target.appendingPathComponent("a.txt")
        let second = target.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: first)
        try Data("b".utf8).write(to: second)

        guard case .open(let openedLink) = FolderLocations.resolve(fileURLs: [link], text: "") else {
            Issue.record("符号链接目录没有被打开")
            return
        }
        #expect(openedLink.count == 1)
        #expect(openedLink[0].lastPathComponent == "link")
        #expect(try opened(FolderLocations.resolve(fileURLs: [first, second], text: "")) == [same(target)])
    }

    @Test func moreThanEightFoldersAreRejectedWhole() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folders = try (0..<9).map { index in
            let folder = root.appendingPathComponent("d\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        }
        #expect(FolderLocations.resolve(fileURLs: folders, text: "") == .tooMany(9))
        #expect(FolderLocations.message(for: .tooMany(9)) == "这些路径分散在 9 个文件夹，一次最多打开 8 个。")
    }

    @Test func visibleNimbleCommanderBeatsHiddenDragDropCopy() {
        let hidden = URL(fileURLWithPath: "/Applications/.NimbleCommander-drag-drop-old.app")
        let visible = URL(fileURLWithPath: "/Applications/Nimble Commander.app")
        let other = URL(fileURLWithPath: "/Users/me/Applications/Files.app")
        #expect(FolderLocations.preferredApplication(among: [hidden, other, visible]) == visible)
        #expect(FolderLocations.preferredApplication(among: [hidden]) == hidden)
        #expect(FolderLocations.preferredApplication(among: []) == nil)
    }

    @Test func offerFollowsKindAndPathShape() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(FolderLocations.canOffer(kind: .file, text: root.path))
        #expect(FolderLocations.canOffer(kind: .code, text: root.path))
        #expect(!FolderLocations.canOffer(kind: .file, text: "PDF"))
        #expect(!FolderLocations.canOffer(kind: .image, text: root.path))
        #expect(!FolderLocations.canOffer(kind: .color, text: root.path))
        #expect(!FolderLocations.canOffer(kind: .link, text: "https://example.com"))
        #expect(!FolderLocations.canOffer(kind: .text, text: ""))
    }

    private func parentPath(_ url: URL) -> String { url.path }
}
