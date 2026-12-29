import AppKit
import Combine
import SwiftUI
import Paste2Core

/// A visible reminder independent of Notification Center's presentation policy.
/// It contains no clipboard content and never activates the app or takes focus.
@MainActor
final class BatteryReminderController {
    private(set) var panel: NSPanel?
    private let present: @MainActor (NSPanel) -> Void
    private let hide: @MainActor (NSPanel) -> Void
    private let visibleFrame: @MainActor () -> NSRect?
    private var screenSubscription: AnyCancellable?
    var onSuppress: ((Int) -> Void)?

    init(present: @escaping @MainActor (NSPanel) -> Void = { $0.orderFrontRegardless() },
         hide: @escaping @MainActor (NSPanel) -> Void = { $0.orderOut(nil) },
         visibleFrame: @escaping @MainActor () -> NSRect? = { (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame },
         notificationCenter: NotificationCenter = .default) {
        self.present = present; self.hide = hide
        self.visibleFrame = visibleFrame
        screenSubscription = notificationCenter.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.positionPanel() }
    }

    func update(_ battery: BatteryStatus?) {
        guard let battery else { dismiss(); return }
        let panel: NSPanel
        if let existing = self.panel { panel = existing }
        else {
            panel = BatteryReminderPanel(contentRect: NSRect(x: 0, y: 0, width: BatteryReminderView.width, height: BatteryReminderView.minimumHeight),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Paste2 · 电量提醒"
            // Like cmux's sticky timer banner, keep the reminder above floating
            // work windows and out of keyboard window cycling.
            panel.isFloatingPanel = true
            // isFloatingPanel resets the level to .floating on macOS 15.
            panel.level = .statusBar
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovable = false
            panel.worksWhenModal = true
            panel.setAccessibilityIdentifier("battery-reminder")
            self.panel = panel
        }
        let content = BatteryReminderHostingView(rootView: BatteryReminderView(
            battery: battery,
            dismiss: { [weak self] in self?.dismiss() },
            suppress: { [weak self] minutes in self?.onSuppress?(minutes) }
        ))
        let size = NSSize(width: BatteryReminderView.width, height: max(BatteryReminderView.minimumHeight, content.fittingSize.height.rounded(.up)))
        // The controller owns sizing and anchoring. Hosting must not resize the
        // window later and move its top edge away from the display corner.
        content.sizingOptions = []
        content.frame = NSRect(origin: .zero, size: size)
        panel.contentView = content
        panel.setContentSize(size)
        positionPanel()
        present(panel)
    }

    func dismiss() { if let panel { hide(panel) } }

    private func positionPanel() {
        guard let panel, let visible = visibleFrame() else { return }
        // Anchor to the active display's work area, independent of the pointer.
        // Screen changes reposition the same card without presenting it again.
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width - 16,
                                     y: visible.maxY - panel.frame.height - 16))
    }
}

private final class BatteryReminderPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BatteryReminderHostingView: NSHostingView<BatteryReminderView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct BatteryReminderView: View {
    static let width: CGFloat = 336
    /// 下限。压制按钮由内容把卡片撑开，不要再用旧高度留白。
    static let minimumHeight: CGFloat = 48
    private static let backgroundColor = Color(red: 0.78, green: 0.12, blue: 0.16)
    let battery: BatteryStatus
    let dismiss: () -> Void
    let suppress: (Int) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Label("Paste2 · 电量提醒", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: dismiss) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            .frame(width: 16, height: 16).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.9))
                        .help("关闭本次提醒").accessibilityLabel("关闭本次电量提醒")
                        .accessibilityIdentifier("close-battery-reminder")
                }
                Text(battery.alertMessage).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text("压制").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                        .accessibilityIdentifier("suppress-battery-reminder")
                    ForEach(BatteryMonitor.suppressMinutes, id: \.self) { minutes in
                        Button { suppress(minutes) } label: {
                            Text("\(minutes) 分钟").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Self.backgroundColor)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(.white, in: Capsule())
                        }.buttonStyle(.plain)
                            .help("\(minutes) 分钟内不再弹出")
                            .accessibilityLabel("\(minutes) 分钟内不再弹出")
                            .accessibilityIdentifier("suppress-battery-reminder-\(minutes)")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(width: Self.width)
        .foregroundStyle(.white)
        .background(Self.backgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.18), lineWidth: 1))
    }
}
