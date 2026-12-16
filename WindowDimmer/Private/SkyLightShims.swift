import Foundation
import ApplicationServices
import CoreGraphics

/// All undocumented API surface lives here, isolated so breakage on a future
/// macOS is contained to this file rather than scattered through the app.
enum SkyLight {
    private typealias AXUIElementGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError

    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)

    private static let getWindowForAXElement: AXUIElementGetWindowFn? = {
        guard let sym = dlsym(rtldDefault, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(sym, to: AXUIElementGetWindowFn.self)
    }()

    /// Maps an AXUIElement window to its CGWindowID. Private, but stable across
    /// macOS releases and widely relied upon (Rectangle, Magnet, etc.).
    static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let getWindowForAXElement else { return nil }
        var wid: UInt32 = 0
        guard getWindowForAXElement(element, &wid) == .success else { return nil }
        return CGWindowID(wid)
    }
}
