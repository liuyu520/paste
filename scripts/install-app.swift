import AppKit
import CryptoKit
import Foundation

// The shell entry point builds using the existing packager. This helper owns the
// bounded, exact-path handoff from a validated bundle to the installed instance.
struct InstallError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 45,
         environment: [String: String]? = nil, log: URL? = nil) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    var output: FileHandle?
    if let log {
        FileManager.default.createFile(atPath: log.path, contents: nil)
        output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
    }
    defer { try? output?.close() }
    try process.run()
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    guard !process.isRunning else {
        // This is only a process created by this helper, never a user's application.
        process.terminate()
        throw InstallError("命令超时：\(executable)。已保留暂存应用和日志。")
    }
    guard process.terminationStatus == 0 else {
        throw InstallError("命令失败（\(process.terminationStatus)）：\(executable)。\(log.map { "日志：\($0.path)" } ?? "")")
    }
}

func canonical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }
func executable(in app: URL) -> URL { app.appendingPathComponent("Contents/MacOS/Paste2") }
func digest(_ app: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: executable(in: app))).map { String(format: "%02x", $0) }.joined()
}

let bundleID = "local.paste2.app"
let target = URL(fileURLWithPath: "/Applications/Paste2.app", isDirectory: true)
let files = FileManager.default

do {
    guard CommandLine.arguments.count == 3 else {
        throw InstallError("Usage: xcrun swift scripts/install-app.swift <built-Paste2.app> <artifacts-directory>")
    }
    let source = canonical(URL(fileURLWithPath: CommandLine.arguments[1]))
    let artifacts = canonical(URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
    guard source != target, Bundle(url: source)?.bundleIdentifier == bundleID,
          files.isExecutableFile(atPath: executable(in: source).path) else { throw InstallError("来源不是可安装的 Paste2 应用。") }
    guard canonical(target) == target else { throw InstallError("安装目标是符号链接，请先核对实际安装位置。") }
    guard files.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
        throw InstallError("没有 /Applications 的写入权限；未修改现有应用。")
    }
    if files.fileExists(atPath: target.path), Bundle(url: target)?.bundleIdentifier != bundleID {
        throw InstallError("目标位置存在其他应用，未覆盖。")
    }
    try files.createDirectory(at: artifacts, withIntermediateDirectories: true)
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", source.path])
    let expectedDigest = try digest(source)
    let staging = target.deletingLastPathComponent().appendingPathComponent(".Paste2-install-\(UUID())", isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    let stagedApp = staging.appendingPathComponent("Paste2.app", isDirectory: true)
    let previousApp = staging.appendingPathComponent("Previous-Paste2.app", isDirectory: true)
    try run("/usr/bin/ditto", ["--norsrc", source.path, stagedApp.path])
    // exFAT stores resource forks as real `._*` files. ditto materializes them inside the
    // bundle on APFS, which breaks the sealed signature ("file added").
    try run("/usr/bin/find", [stagedApp.path, "-name", "._*", "-delete"])
    // Match the universal package's permissions when the source is on an external volume.
    try run("/usr/bin/find", [stagedApp.path, "-type", "d", "-exec", "/bin/chmod", "755", "{}", "+"])
    try run("/usr/bin/find", [stagedApp.path, "-type", "f", "-exec", "/bin/chmod", "644", "{}", "+"])
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable(in: stagedApp).path)
    try run("/usr/bin/find", [stagedApp.path, "-name", "._*", "-delete"])
    try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedApp.path])

    // Validate the actual relocated Release before stopping the installed instance.
    var testEnvironment = ProcessInfo.processInfo.environment
    testEnvironment["PASTE2_ARTIFACTS"] = artifacts.path
    testEnvironment["NSUnbufferedIO"] = "YES"
    // 隔离自测含多段界面等待，45 秒在这台机器上会截断尚未写完的报告。
    try run(executable(in: stagedApp).path, ["--self-test"], timeout: 120, environment: testEnvironment,
            log: artifacts.appendingPathComponent("self-test.log"))
    let report = try JSONSerialization.jsonObject(with: Data(contentsOf: artifacts.appendingPathComponent("smoke-test.json"))) as? [String: Any]
    guard report?["result"] as? String == "passed", try digest(stagedApp) == expectedDigest else {
        throw InstallError("暂存应用未通过验收，未替换现有应用。")
    }

    let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    guard running.count <= 1, running.allSatisfy({ $0.bundleURL.map(canonical) == target }) else {
        throw InstallError("发现其他位置的 Paste2 实例，未自动退出或替换。请核对 before.json 和运行路径。")
    }
    let oldPID = running.first?.processIdentifier
    for application in running {
        guard application.terminate() else { throw InstallError("Paste2 拒绝正常退出，未替换；暂存应用：\(stagedApp.path)") }
        let deadline = Date().addingTimeInterval(15)
        while !application.isTerminated && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        guard application.isTerminated else { throw InstallError("Paste2 退出超时，未强制终止或替换；暂存应用：\(stagedApp.path)") }
    }
    guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else {
        throw InstallError("切换前又出现了 Paste2 实例，已停止安装。")
    }
    let replacing = files.fileExists(atPath: target.path)
    if replacing {
        guard canonical(target) == target, Bundle(url: target)?.bundleIdentifier == bundleID else {
            throw InstallError("目标应用在安装期间发生变化，已停止替换。")
        }
        try files.moveItem(at: target, to: previousApp)
    }
    do {
        try files.moveItem(at: stagedApp, to: target)
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", target.path])
        guard try digest(target) == expectedDigest else { throw InstallError("安装后的程序与已验收版本不一致。") }
    } catch {
        // Restore the previous bundle before launching anything if replacement fails.
        if files.fileExists(atPath: target.path) { try files.moveItem(at: target, to: staging.appendingPathComponent("Failed-Paste2.app")) }
        if replacing { try files.moveItem(at: previousApp, to: target) }
        throw error
    }
    try run("/usr/bin/open", [target.path])
    let launchDeadline = Date().addingTimeInterval(15)
    var installed: NSRunningApplication?
    repeat {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if applications.count == 1, let app = applications.first, app.bundleURL.map(canonical) == target, app.isFinishedLaunching {
            installed = app; break
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    } while Date() < launchDeadline
    guard let installed else { throw InstallError("安装后启动核验失败。旧应用保留在：\(previousApp.path)") }
    let receipt: [String: Any] = ["installedApp": target.path, "sha256": expectedDigest,
        "previousPID": oldPID.map { Int($0) } as Any? ?? NSNull(), "pid": Int(installed.processIdentifier),
        "previousApp": replacing ? previousApp.path as Any : NSNull(), "source": source.path,
        "installedAt": ISO8601DateFormatter().string(from: Date())]
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
        .write(to: artifacts.appendingPathComponent("install.json"))
    print("已安装并启动：\(target.path)（PID \(installed.processIdentifier)）")
    if replacing { print("旧应用备份：\(previousApp.path)") }
} catch {
    FileHandle.standardError.write(Data("安装失败：\(error.localizedDescription)\n".utf8))
    exit(1)
}
