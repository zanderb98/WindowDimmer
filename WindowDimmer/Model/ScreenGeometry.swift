import AppKit

enum ScreenGeometry {
    /// Accessibility and Quartz global coordinates use a top-left origin
    /// anchored to the primary screen. AppKit's NSWindow frames use a
    /// bottom-left origin. This converts an AX frame into one usable with
    /// NSWindow.setFrame.
    static func appKitFrame(fromAXFrame axFrame: CGRect) -> CGRect {
        guard let primary = NSScreen.screens.first else { return axFrame }
        let flippedY = primary.frame.maxY - axFrame.origin.y - axFrame.height
        return CGRect(x: axFrame.origin.x, y: flippedY, width: axFrame.width, height: axFrame.height)
    }
}

extension CGRect {
    /// True when every edge is within `tolerance` points of `other`'s.
    func isApproximatelyEqual(to other: CGRect, tolerance: CGFloat = 0.5) -> Bool {
        abs(minX - other.minX) <= tolerance
            && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance
            && abs(height - other.height) <= tolerance
    }
}
