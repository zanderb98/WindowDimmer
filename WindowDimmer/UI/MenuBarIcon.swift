import SwiftUI
import AppKit

/// The menu bar label: the same moon in both states, drawn faded when
/// paused. The faded version is a pre-rendered template image rather than
/// an `.opacity` modifier, because the menu bar renders the label to a
/// template image and ignores view modifiers like opacity. Template alpha
/// is preserved, so the moon tints correctly in light and dark menu bars.
struct MenuBarIcon: View {
    let isPaused: Bool

    private static let activeImage = makeImage(alpha: 1)
    private static let pausedImage = makeImage(alpha: 0.4)

    var body: some View {
        Image(nsImage: isPaused ? Self.pausedImage : Self.activeImage)
    }

    private static func makeImage(alpha: CGFloat) -> NSImage {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: "moon.fill", accessibilityDescription: "Window Dimmer")?
            .withSymbolConfiguration(configuration) else { return NSImage() }

        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
        image.isTemplate = true
        return image
    }
}
