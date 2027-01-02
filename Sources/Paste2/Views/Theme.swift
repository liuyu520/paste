import SwiftUI
import Paste2Core

enum Palette {
    static let accent = Color(red: 0.20, green: 0.43, blue: 0.96)
    static let boardColors = ["blue", "orange", "purple", "green", "pink"]
    static func color(_ name: String) -> Color {
        switch name {
        case "orange": return .orange
        case "purple": return .purple
        case "green": return .green
        case "pink": return .pink
        default: return accent
        }
    }
    static func tint(_ kind: ClipKind) -> Color {
        switch kind {
        case .text: return Color(red: 0.38, green: 0.46, blue: 0.59)
        case .link: return accent
        case .code: return Color(red: 0.47, green: 0.33, blue: 0.79)
        case .image: return Color(red: 0.20, green: 0.57, blue: 0.45)
        case .file: return Color(red: 0.85, green: 0.53, blue: 0.19)
        case .color: return Color(red: 0.78, green: 0.37, blue: 0.49)
        }
    }
    static func hex(_ value: String) -> Color? {
        var value = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
        if value.count == 3 { value = value.map { "\($0)\($0)" }.joined() }
        guard [6, 8].contains(value.count), let number = UInt64(value, radix: 16) else { return nil }
        if value.count == 8 {
            return Color(red: Double((number >> 24) & 255) / 255, green: Double((number >> 16) & 255) / 255,
                         blue: Double((number >> 8) & 255) / 255, opacity: Double(number & 255) / 255)
        }
        return Color(red: Double((number >> 16) & 255) / 255, green: Double((number >> 8) & 255) / 255, blue: Double(number & 255) / 255)
    }
}

struct MaterialBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 3)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.primary.opacity(0.08), lineWidth: 0.5))
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var width: CGFloat = 28
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).frame(width: width, height: 28)
        }.buttonStyle(.plain).foregroundStyle(.secondary).help(help).accessibilityLabel(help)
    }
}
