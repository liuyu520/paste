import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// Adapted from the local macos-menubar-app read-only inspector for floating panels.
// Never launches, activates, terminates, reads clipboard contents or requests permission.

func usage(_ message: String? = nil) -> Never {
    let help = """
    \(message.map { "\($0)\n" } ?? "")Usage:
      xcrun swift inspect-app.swift (--bundle-id ID | --pid PID) [--expect-app PATH] [--require-visible] [--require-control ID]
      xcrun swift inspect-app.swift --self-test

    No assertions: exit 0 means metadata was read, even if no app is running.
    Assertions: exit 1 if app identity, visible content or a requested control is not confirmed.
    Control probing reads identifiers only; unavailable accessibility permission is reported without prompting.
    Invalid arguments: exit 2. No application or system state is changed.

    """
    FileHandle.standardError.write(Data(help.utf8))
    exit(message == nil ? 0 : 2)
}

let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
let floatingLevel = Int(CGWindowLevelForKey(.floatingWindow))
let bannerLevel = Int(CGWindowLevelForKey(.statusWindow))

func isVisibleContentWindow(_ window: [String: Any], onScreenIDs: Set<Int>?) -> Bool? {
    guard let onScreenIDs else { return nil }
    guard let id = window[kCGWindowNumber as String] as? Int,
          onScreenIDs.contains(id),
          let level = window[kCGWindowLayer as String] as? Int,
          [normalLevel, floatingLevel, bannerLevel].contains(level),
          let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
          let bounds = window[kCGWindowBounds as String] as? [String: Any],
          let width = bounds["Width"] as? Double, width >= 80,
          let height = bounds["Height"] as? Double, height >= 60 else { return false }
    return true
}

func probeControl(in applications: [NSRunningApplication], identifier: String) -> [String: Any] {
    guard !applications.isEmpty else { return ["status": "not-running", "found": false] }
    guard AXIsProcessTrusted() else { return ["status": "permission-unavailable", "found": NSNull()] }
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
    let deadline = Date().addingTimeInterval(3)
    var queriedWindows = false
    var visited = 0
    for application in applications {
        guard Date() < deadline else { return ["status": "search-limit-reached", "found": NSNull()] }
        let root = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        guard var queue = attribute(root, kAXWindowsAttribute) as? [AXUIElement] else { continue }
        queriedWindows = true
        while let element = queue.popLast() {
            guard visited < 3000, Date() < deadline else {
                return ["status": "search-limit-reached", "found": NSNull()]
            }
            visited += 1
            AXUIElementSetMessagingTimeout(element, 0.15)
            if attribute(element, kAXIdentifierAttribute) as? String == identifier {
                return ["status": "found", "found": true, "pid": Int(application.processIdentifier),
                        "identifier": identifier,
                        "enabled": (attribute(element, kAXEnabledAttribute) as? Bool) as Any? ?? NSNull(),
                        "role": (attribute(element, kAXRoleAttribute) as? String) as Any? ?? NSNull()]
            }
            // Do not read titles, values or clipboard history text from the accessibility tree.
            queue.append(contentsOf: attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [])
        }
    }
    return queriedWindows ? ["status": "not-found-in-current-windows", "found": false]
        : ["status": "windows-unavailable", "found": NSNull()]
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments == ["--self-test"] {
    func window(level: Int, alpha: Double = 1, width: Double = 1200, height: Double = 380) -> [String: Any] {
        [kCGWindowNumber as String: 42, kCGWindowLayer as String: level,
         kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: ["Width": width, "Height": height]]
    }
    let checks: [(String, Bool)] = [
        ("normal window", isVisibleContentWindow(window(level: normalLevel), onScreenIDs: [42]) == true),
        ("floating shelf", isVisibleContentWindow(window(level: floatingLevel), onScreenIDs: [42]) == true),
        ("hidden window", isVisibleContentWindow(window(level: floatingLevel), onScreenIDs: []) == false),
        ("transparent window", isVisibleContentWindow(window(level: normalLevel, alpha: 0), onScreenIDs: [42]) == false),
        ("top-right reminder", isVisibleContentWindow(window(level: bannerLevel, width: 360, height: 112), onScreenIDs: [42]) == true),
        ("menu bar icon", isVisibleContentWindow(window(level: bannerLevel, width: 38, height: 37), onScreenIDs: [42]) == false),
        ("hidden reminder", isVisibleContentWindow(window(level: bannerLevel, width: 360, height: 112), onScreenIDs: []) == false),
        ("tiny window", isVisibleContentWindow(window(level: normalLevel, width: 38, height: 37), onScreenIDs: [42]) == false),
        ("unavailable window list", isVisibleContentWindow(window(level: floatingLevel), onScreenIDs: nil) == nil)
    ]
    for (name, passed) in checks where !passed {
        FileHandle.standardError.write(Data("FAILED: \(name)\n".utf8))
    }
    let failed = checks.contains { !$0.1 }
    print("\(checks.filter { $0.1 }.count)/\(checks.count) window-classification checks passed")
    exit(failed ? 1 : 0)
}

var bundleID: String?
var selectedPID: pid_t?
var expectedApp: URL?
var requireVisible = false
var requiredControl: String?
var index = 0
while index < arguments.count {
    let option = arguments[index]
    func value() -> String {
        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--"), !arguments[index + 1].isEmpty
        else { usage("Missing value for \(option).") }
        index += 1
        return arguments[index]
    }
    switch option {
    case "--bundle-id":
        guard bundleID == nil else { usage("Repeated --bundle-id.") }
        bundleID = value()
    case "--pid":
        guard selectedPID == nil, let pid = Int32(value()), pid > 0 else { usage("Provide one positive PID.") }
        selectedPID = pid
    case "--expect-app":
        guard expectedApp == nil else { usage("Repeated --expect-app.") }
        expectedApp = URL(fileURLWithPath: value()).standardizedFileURL.resolvingSymlinksInPath()
    case "--require-visible": requireVisible = true
    case "--require-control":
        guard requiredControl == nil else { usage("Repeated --require-control.") }
        requiredControl = value()
    case "--help", "-h": usage()
    default: usage("Unknown argument: \(option)")
    }
    index += 1
}
guard (bundleID != nil) != (selectedPID != nil) else { usage("Select exactly one bundle ID or PID.") }

let apps: [NSRunningApplication]
if let bundleID { apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) }
else if let selectedPID, let app = NSRunningApplication(processIdentifier: selectedPID) { apps = [app] }
else { apps = [] }

let allWindows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
let screenWindows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
let screenIDs = screenWindows.map { Set($0.compactMap { $0[kCGWindowNumber as String] as? Int }) }
let windowListAvailable = allWindows != nil && screenWindows != nil
let expectedAppMatches: Bool? = expectedApp.map { expected in
    apps.count == 1 && apps[0].bundleURL?.standardizedFileURL.resolvingSymlinksInPath() == expected
}
var confirmedVisible = false
let reports: [[String: Any]] = apps.map { app in
    let windows = (allWindows ?? []).filter { ($0[kCGWindowOwnerPID as String] as? Int) == Int(app.processIdentifier) }
    let details: [[String: Any]] = windows.map { window in
        let id = window[kCGWindowNumber as String] as? Int ?? -1
        let contentVisible = isVisibleContentWindow(window, onScreenIDs: screenIDs)
        if contentVisible == true { confirmedVisible = true }
        return [
            "id": id,
            "layer": window[kCGWindowLayer as String] ?? NSNull(),
            "bounds": window[kCGWindowBounds as String] ?? NSNull(),
            "alpha": window[kCGWindowAlpha as String] ?? NSNull(),
            "isOnScreen": screenIDs.map { $0.contains(id) } as Any? ?? NSNull(),
            "isVisibleContentWindow": contentVisible as Any? ?? NSNull()
        ]
    }
    return [
        "pid": Int(app.processIdentifier),
        "bundleID": app.bundleIdentifier as Any? ?? NSNull(),
        "bundlePath": app.bundleURL?.path as Any? ?? NSNull(),
        "executablePath": app.executableURL?.path as Any? ?? NSNull(),
        "isActive": app.isActive,
        "isHidden": app.isHidden,
        "activationPolicy": app.activationPolicy.rawValue,
        "windows": details
    ]
}

var result: [String: Any] = [
    "capturedAt": ISO8601DateFormatter().string(from: Date()),
    "runningApplicationCount": apps.count,
    "windowListAvailable": windowListAvailable,
    "visibleContentConfirmed": windowListAvailable ? confirmedVisible as Any : NSNull(),
    "contentWindowLevels": [normalLevel, floatingLevel, bannerLevel],
    "screenCaptureAllowedForProbe": CGPreflightScreenCaptureAccess(),
    "applications": reports
]
if let bundleID { result["selector"] = ["bundleID": bundleID] }
if let selectedPID { result["selector"] = ["pid": Int(selectedPID)] }
if let expectedApp {
    result["expectedApp"] = expectedApp.path
    result["expectedAppMatches"] = expectedAppMatches
}
if requireVisible { result["requiredVisibleContentPresent"] = windowListAvailable && confirmedVisible }
var controlConfirmed = true
if let requiredControl {
    let probe: [String: Any] = expectedAppMatches == false
        ? ["status": "identity-mismatch", "found": NSNull()]
        : probeControl(in: apps, identifier: requiredControl)
    result["requiredControl"] = requiredControl
    result["controlProbe"] = probe
    controlConfirmed = probe["found"] as? Bool == true
}
let json = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
FileHandle.standardOutput.write(json)
FileHandle.standardOutput.write(Data("\n".utf8))
exit(expectedAppMatches == false || (requireVisible && (!windowListAvailable || !confirmedVisible)) || !controlConfirmed ? 1 : 0)
