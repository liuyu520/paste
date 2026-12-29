// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Paste2",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Paste2", targets: ["Paste2"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts.git", exact: "3.1.0")
    ],
    targets: [
        .target(name: "Paste2Core", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .executableTarget(name: "Paste2", dependencies: [
            "Paste2Core", .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")
        ]),
        .testTarget(name: "Paste2CoreTests", dependencies: ["Paste2Core"])
    ],
    swiftLanguageModes: [.v5]
)
