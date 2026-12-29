import SwiftUI
import AppKit

struct MenuBarLabelView: View {
    @ObservedObject var state: MenuBarState

    private static let normalDot = makeStatusDot(color: NSColor(calibratedRed: 0.22, green: 0.78, blue: 0.45, alpha: 1.0))
    private static let warningDot = makeStatusDot(color: NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.12, alpha: 1.0))
    private static let criticalDot = makeStatusDot(color: NSColor(calibratedRed: 0.95, green: 0.27, blue: 0.24, alpha: 1.0))

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: dotImage)
                .renderingMode(.original)
            Text(state.statusText)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
        }
    }

    private var dotImage: NSImage {
        switch state.alertLevel {
        case .normal: return Self.normalDot
        case .warning: return Self.warningDot
        case .critical: return Self.criticalDot
        }
    }

    private static func makeStatusDot(color: NSColor) -> NSImage {
        let size = NSSize(width: 8, height: 8)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
