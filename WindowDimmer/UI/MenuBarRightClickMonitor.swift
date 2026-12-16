import AppKit

/// Detects right-clicks on the menu bar status item. SwiftUI's MenuBarExtra
/// renders its label as a static icon image rather than a live interactive
/// view, so there's no view in that hierarchy that can ever receive a real
/// mouseDown. Instead, this watches for right-clicks anywhere in the app
/// and checks whether they land inside the status item's own backing
/// window (a private AppKit window class, identified here by name since
/// there's no public API for it).
final class MenuBarRightClickMonitor {
    private var monitor: Any?

    init(action: @escaping () -> Void) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
            guard let statusWindow = NSApp.windows.first(where: { String(describing: type(of: $0)).contains("StatusBar") }) else {
                return event
            }
            guard statusWindow.frame.contains(NSEvent.mouseLocation) else { return event }
            action()
            return nil
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}
