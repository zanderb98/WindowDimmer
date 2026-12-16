import AppKit
import ApplicationServices

/// A single on-screen window, identified by its CGWindowID.
struct ManagedWindow: Identifiable {
    let windowID: CGWindowID
    let pid: pid_t
    let appName: String
    let appIcon: NSImage?
    let title: String
    var frame: CGRect
    let axElement: AXUIElement

    var id: CGWindowID { windowID }
}
