import AppKit
import ApplicationServices

/// Builds the window picker list purely via the Accessibility API. This
/// deliberately avoids CGWindowListCopyWindowInfo's kCGWindowName, which
/// requires Screen Recording permission on modern macOS; bounds and identity
/// are available through AX with only the Accessibility grant.
enum WindowEnumerator {
    static func enumerate() -> [ManagedWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var windows: [ManagedWindow] = []

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard app.processIdentifier != ownPID else { continue }
            windows.append(contentsOf: windowsForApp(app))
        }
        return windows
    }

    private static func windowsForApp(_ app: NSRunningApplication) -> [ManagedWindow] {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)

        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return []
        }

        return axWindows.compactMap { managedWindow(from: $0, app: app) }
    }

    private static func managedWindow(from element: AXUIElement, app: NSRunningApplication) -> ManagedWindow? {
        var subroleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef)
        guard (subroleRef as? String) == kAXStandardWindowSubrole else { return nil }

        guard let windowID = SkyLight.windowID(for: element) else { return nil }
        guard let frame = frame(of: element) else { return nil }

        var titleRef: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
        let title = (titleRef as? String) ?? ""

        return ManagedWindow(
            windowID: windowID,
            pid: app.processIdentifier,
            appName: app.localizedName ?? "Unknown",
            appIcon: app.icon,
            title: title.isEmpty ? (app.localizedName ?? "Untitled") : title,
            frame: frame,
            axElement: element
        )
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionRef as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else {
            return nil
        }

        return CGRect(origin: position, size: size)
    }

    /// The window the app itself reports as focused, plus its main window
    /// (which differs while a sheet or dialog has focus). Unlike the
    /// topmost on-screen window, this isn't fooled by transient popups such
    /// as tab previews, tooltips and hover cards, which are separate
    /// windows stacked above the real one but never take focus. Nil if the
    /// app doesn't answer.
    static func activeWindowIDs(pid: pid_t) -> (focused: CGWindowID?, all: Set<CGWindowID>)? {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.1)

        func windowID(forAttribute attribute: String) -> CGWindowID? {
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, attribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            return SkyLight.windowID(for: ref as! AXUIElement)
        }

        let focused = windowID(forAttribute: kAXFocusedWindowAttribute)
        let main = windowID(forAttribute: kAXMainWindowAttribute)
        let all = Set([focused, main].compactMap { $0 })
        return all.isEmpty ? nil : (focused ?? main, all)
    }

    /// False only when the element definitively no longer exists. Timeouts
    /// and other transient errors (a busy or hung app) count as alive.
    static func isAlive(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) != .invalidUIElement
    }
}

/// One read of the window server's on-screen, normal-level windows, ordered
/// front to back, in the same top-left coordinates as AX. Taken once per
/// refresh and shared by every dim session, since the underlying call is
/// the most expensive part of keeping overlays in sync.
struct WindowSnapshot {
    struct Entry {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
    }

    let entries: [Entry]

    static func capture() -> WindowSnapshot {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return WindowSnapshot(entries: [])
        }

        var entries: [Entry] = []
        for entry in info {
            guard let number = entry[kCGWindowNumber as String] as? Int,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: NSNumber] else { continue }

            let frame = CGRect(
                x: bounds["X"]?.doubleValue ?? 0,
                y: bounds["Y"]?.doubleValue ?? 0,
                width: bounds["Width"]?.doubleValue ?? 0,
                height: bounds["Height"]?.doubleValue ?? 0
            )
            // Skip invisible and tiny helper windows: they'd punch bogus
            // holes in overlays and churn focus-mode bookkeeping.
            let alpha = (entry[kCGWindowAlpha as String] as? Double) ?? 1
            guard alpha > 0.01, frame.width >= 20, frame.height >= 20 else { continue }

            let pid = (entry[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) } ?? 0
            entries.append(Entry(id: CGWindowID(number), pid: pid, frame: frame))
        }
        return WindowSnapshot(entries: entries)
    }

    /// Current frame of `id`, or nil when it isn't on the active Space's
    /// screen (minimized, hidden, on another Space, or closed).
    func frame(of id: CGWindowID) -> CGRect? {
        entries.first { $0.id == id }?.frame
    }

    /// Frames of every window stacked in front of `id`, or nil when `id`
    /// isn't on screen. Used to figure out which part of a dimmed window's
    /// overlay is actually exposed, since the window server won't let a
    /// background app reorder its own windows above another app's active
    /// one — the overlay has to visually get out of the way instead.
    func framesAbove(_ id: CGWindowID) -> [CGRect]? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries[..<index].map(\.frame)
    }

    func frontmostWindowID(excludingPID pid: pid_t) -> CGWindowID? {
        entries.first { $0.pid != pid }?.id
    }

    func windowIDs(excludingPID pid: pid_t) -> Set<CGWindowID> {
        Set(entries.lazy.filter { $0.pid != pid }.map(\.id))
    }
}
