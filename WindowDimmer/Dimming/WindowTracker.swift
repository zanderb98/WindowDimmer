import AppKit
import ApplicationServices

/// Shares one AXObserver per process. Several dimmed windows from the same
/// app would otherwise each create their own observer and each register an
/// identical app-level focus notification, firing duplicate callbacks.
@MainActor
final class AXObserverPool {
    static let shared = AXObserverPool()

    private struct Entry {
        let observer: AXObserver
        var refCount: Int
    }

    private var entries: [pid_t: Entry] = [:]

    /// Fired when any observed app changes its focused window.
    var onFocusChanged: (() -> Void)?

    private init() {}

    func acquire(pid: pid_t) -> AXObserver? {
        if var entry = entries[pid] {
            entry.refCount += 1
            entries[pid] = entry
            return entry.observer
        }

        var observerRef: AXObserver?
        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let name = notification as String
            MainActor.assumeIsolated {
                if name == kAXFocusedWindowChangedNotification {
                    // App-level notification: refcon is the pool itself.
                    Unmanaged<AXObserverPool>.fromOpaque(refcon).takeUnretainedValue().onFocusChanged?()
                } else {
                    // Window-level notification: refcon is the tracker.
                    Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue().handle(notification: name)
                }
            }
        }

        guard AXObserverCreate(pid, callback, &observerRef) == .success, let observer = observerRef else { return nil }

        // Raising/focusing a window doesn't move or resize it, so AX is the
        // only fast signal for it. AX posts focus changes on the application
        // element only.
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        AXObserverAddNotification(observer, AXUIElementCreateApplication(pid), kAXFocusedWindowChangedNotification as CFString, refcon)

        // .commonModes keeps notifications flowing while the user is
        // live-dragging or resizing another window (default-mode run loops
        // pause during tracking loops).
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)

        entries[pid] = Entry(observer: observer, refCount: 1)
        return observer
    }

    func release(pid: pid_t) {
        guard var entry = entries[pid] else { return }
        entry.refCount -= 1
        if entry.refCount > 0 {
            entries[pid] = entry
            return
        }
        AXObserverRemoveNotification(entry.observer, AXUIElementCreateApplication(pid), kAXFocusedWindowChangedNotification as CFString)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
        entries.removeValue(forKey: pid)
    }
}

/// Observes a single window via the Accessibility API. AX events are only a
/// low-latency hint that something changed; DimController re-reads the real
/// state from the window server, so the tracker just reports "changed" and
/// "destroyed".
@MainActor
final class WindowTracker {
    private static let windowNotifications = [
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXUIElementDestroyedNotification
    ]

    private let axElement: AXUIElement
    private let pid: pid_t
    private var observer: AXObserver?
    private var isInvalidated = false

    var onChange: (() -> Void)?
    var onDestroyed: (() -> Void)?

    init(axElement: AXUIElement, pid: pid_t) {
        self.axElement = axElement
        self.pid = pid
        // Keep a hung app from stalling the main thread for the 6s default.
        AXUIElementSetMessagingTimeout(axElement, 0.25)

        guard let observer = AXObserverPool.shared.acquire(pid: pid) else { return }
        self.observer = observer
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for name in Self.windowNotifications {
            AXObserverAddNotification(observer, axElement, name as CFString, refcon)
        }
    }

    fileprivate func handle(notification: String) {
        guard !isInvalidated else { return }
        if notification == kAXUIElementDestroyedNotification {
            onDestroyed?()
        } else {
            onChange?()
        }
    }

    /// Must be called before the tracker is discarded.
    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        guard let observer else { return }
        for name in Self.windowNotifications {
            AXObserverRemoveNotification(observer, axElement, name as CFString)
        }
        AXObserverPool.shared.release(pid: pid)
        self.observer = nil
    }
}
