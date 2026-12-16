import AppKit

/// A borderless, click-through panel painted over a target window's frame.
final class DimOverlayWindow: NSPanel {
    /// Approximate corner radius of a modern macOS window. There's no public
    /// API for the real value (it varies with toolbar style), so this is a
    /// close fit that avoids both dark corner nubs and undimmed slivers.
    static let cornerRadius: CGFloat = 16

    /// The target's frame in AX (top-left) coordinates as last applied.
    private(set) var axFrame: CGRect
    private var isShown = false
    /// Last cutouts handed to the view, so identical updates are skipped
    /// instead of rebuilding the mask on every poll.
    private var lastCutouts: [CGRect]?

    init(axFrame: CGRect, fraction: Double) {
        self.axFrame = axFrame
        let frame = ScreenGeometry.appKitFrame(fromAXFrame: axFrame)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        // NSPanel hides itself when its owning app resigns active status by
        // default, which happens on essentially every click into another
        // app's window — exactly when the overlay most needs to stay put.
        hidesOnDeactivate = false
        // .floating always composites above normal-level windows regardless
        // of which app is active. Matching the target's exact level and
        // reordering relative to it — via either NSWindow.order(relativeTo:)
        // or the private CGSOrderWindow — only works while WindowDimmer
        // itself (or the target's own app) is frontmost: the window server
        // silently no-ops any attempt by a background app to reorder above
        // the currently active app's window, even though the private call
        // reports success. So instead the overlay always stays on top, and
        // updateOcclusion(against:) punches holes out of it wherever a
        // window that's genuinely in front of the target actually sits.
        level = .floating
        // Deliberately NOT .canJoinAllSpaces: the overlay belongs to the
        // Space its target is on, and DimController hides it whenever the
        // target isn't on the active Space.
        collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]

        let view = DimView(fraction: fraction)
        view.frame = NSRect(origin: .zero, size: frame.size)
        contentView = view
    }

    private var dimView: DimView {
        contentView as! DimView
    }

    func setFraction(_ fraction: Double) {
        dimView.fraction = fraction
    }

    /// Shows or hides the overlay, doing nothing if it's already in the
    /// requested state.
    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if shown {
            orderFrontRegardless()
        } else {
            orderOut(nil)
        }
    }

    /// Moves/resizes the overlay to match `axFrame`. Returns whether
    /// anything actually changed.
    @discardableResult
    func syncFrame(to axFrame: CGRect) -> Bool {
        guard !self.axFrame.isApproximatelyEqual(to: axFrame) else { return false }
        self.axFrame = axFrame
        lastCutouts = nil
        setFrame(ScreenGeometry.appKitFrame(fromAXFrame: axFrame), display: true)
        return true
    }

    /// Clips the dim to exclude any part of `occludingAXFrames` (in the same
    /// top-left coordinate space as `axFrame`/AX) that overlaps this
    /// overlay, so a window genuinely in front of the target shows through
    /// instead of getting painted over. Returns whether the clip changed.
    @discardableResult
    func updateOcclusion(against occludingAXFrames: [CGRect]) -> Bool {
        let overlayFrame = frame
        let overlayBounds = CGRect(origin: .zero, size: overlayFrame.size)
        // Cutouts stay unclipped so a window extending past the overlay
        // still gets correctly rounded corners where it actually ends.
        let localCutouts = occludingAXFrames.compactMap { axRect -> CGRect? in
            let appKitRect = ScreenGeometry.appKitFrame(fromAXFrame: axRect)
            let local = appKitRect.offsetBy(dx: -overlayFrame.origin.x, dy: -overlayFrame.origin.y)
            return local.intersection(overlayBounds).isEmpty ? nil : local
        }
        guard localCutouts != lastCutouts else { return false }
        lastCutouts = localCutouts
        dimView.setOcclusionCutouts(localCutouts)
        return true
    }
}

private final class DimView: NSView {
    private let maskLayer = CAShapeLayer()

    var fraction: Double {
        didSet {
            guard fraction != oldValue, let layer else { return }
            let newColor = NSColor.black.withAlphaComponent(fraction).cgColor
            // A layer-backed view's own layer doesn't animate implicitly,
            // so fade explicitly (from wherever a running fade currently
            // is) rather than snapping when a window gains or loses focus.
            let fade = CABasicAnimation(keyPath: "backgroundColor")
            fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
            fade.toValue = newColor
            fade.duration = 0.15
            layer.add(fade, forKey: "fade")
            layer.backgroundColor = newColor
        }
    }

    init(fraction: Double) {
        self.fraction = fraction
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(fraction).cgColor
        // Windows have rounded corners; a square overlay leaves visible dark
        // nubs at the four corners otherwise.
        layer?.cornerRadius = DimOverlayWindow.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        maskLayer.fillColor = CGColor(gray: 0, alpha: 1)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Masks the dim so it's opaque everywhere except `cutouts` (view-local,
    /// bottom-left coordinates). The cutouts are unioned first so overlaps
    /// merge cleanly, then subtracted from the full bounds — a single cheap
    /// vector path rather than a full-resolution bitmap.
    func setOcclusionCutouts(_ cutouts: [CGRect]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard !cutouts.isEmpty, bounds.width > 0, bounds.height > 0 else {
            layer?.mask = nil
            return
        }

        let radius = DimOverlayWindow.cornerRadius
        let paths = cutouts.map { rect -> CGPath in
            let r = min(radius, rect.width / 2, rect.height / 2)
            return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        }
        let union = paths.dropFirst().reduce(paths[0]) { $0.union($1) }

        maskLayer.frame = bounds
        maskLayer.path = CGPath(rect: bounds, transform: nil).subtracting(union)
        layer?.mask = maskLayer
    }
}
