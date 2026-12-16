import AppKit
import Observation

/// Owns every active dim session. A session is one dimmed window: its
/// overlay panel, its AX tracker, and the current dim fraction. Dim state
/// is in-memory only and cleared when the app quits; only the default dim
/// level and focus-mode preference persist.
///
/// All overlay state (position, visibility, occlusion) is derived from a
/// single window-server snapshot per refresh, which is the one source of
/// truth. AX notifications, app activation, Space changes and a short poll
/// only decide *when* to refresh.
@MainActor
@Observable
final class DimController {
    struct Session {
        var window: ManagedWindow
        var overlay: DimOverlayWindow
        var tracker: WindowTracker
        var fraction: Double
        /// Creation order, so the UI lists sessions stably.
        let order: Int
        /// True for windows dimmed as part of the "all except one window"
        /// focus group, which is controlled by a single shared slider
        /// instead of getting its own row.
        var isFocusGroup = false
    }

    private static let idleInterval: TimeInterval = 0.2
    private static let activeInterval: TimeInterval = 1.0 / 60.0
    private static let focusResyncInterval: TimeInterval = 3

    private(set) var sessions: [CGWindowID: Session] = [:]
    private(set) var isPaused = false
    private(set) var followFocus: Bool
    private(set) var defaultFraction: Double
    /// The window the focus group leaves clear, or nil when there's no
    /// focus group.
    private(set) var focusTarget: ManagedWindow?
    /// Dim level shared by every window in the focus group.
    private(set) var focusFraction: Double
    /// When enabled, a dimmed window that's currently the active (frontmost)
    /// one is dimmed to `activeFraction` instead of its normal level.
    private(set) var activeDimEnabled: Bool
    private(set) var activeFraction: Double

    /// Individually dimmed sessions (not part of the focus group), in the
    /// order they were created.
    var individualSessions: [Session] {
        sessions.values.filter { !$0.isFocusGroup }.sorted { $0.order < $1.order }
    }

    var focusGroupCount: Int {
        sessions.values.filter(\.isFocusGroup).count
    }

    @ObservationIgnored private let ownPID = ProcessInfo.processInfo.processIdentifier
    @ObservationIgnored private var nextOrder = 0
    /// The window kept clear by a one-shot target (scope button) focus. While
    /// set, the app keeps watching for new windows and dims them, the same
    /// way Focus Mode does, but the clear window never changes.
    @ObservationIgnored private var pinnedTargetID: CGWindowID?
    /// The active app's focused and main windows as of the last refresh.
    @ObservationIgnored private var activeWindowIDs: Set<CGWindowID> = []
    @ObservationIgnored private var focusedWindowID: CGWindowID?
    @ObservationIgnored private var lastFrontID: CGWindowID?
    @ObservationIgnored private var lastOnScreenIDs: Set<CGWindowID> = []
    @ObservationIgnored private var lastFocusSync = Date.distantPast
    @ObservationIgnored private var lastChange = Date.distantPast
    @ObservationIgnored private var lastAliveCheck = Date.distantPast
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var currentInterval: TimeInterval = 0
    // deinit runs nonisolated, so these can't be MainActor-isolated storage
    // even though every other access to them happens on the main actor.
    @ObservationIgnored nonisolated(unsafe) private var timer: Timer?
    @ObservationIgnored nonisolated(unsafe) private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init() {
        let defaults = UserDefaults.standard
        let savedFraction = defaults.object(forKey: DimSettings.fractionKey) as? Double ?? DimSettings.fallbackFraction
        defaultFraction = savedFraction
        focusFraction = defaults.object(forKey: DimSettings.focusFractionKey) as? Double ?? savedFraction
        activeDimEnabled = defaults.bool(forKey: DimSettings.activeDimEnabledKey)
        activeFraction = defaults.object(forKey: DimSettings.activeFractionKey) as? Double ?? DimSettings.fallbackActiveFraction
        followFocus = defaults.bool(forKey: DimSettings.followFocusKey) && AccessibilityPermission.isTrusted()

        // A window being raised in front of a dimmed one doesn't produce an
        // AX notification we can observe directly, so re-read the stacking
        // order whenever any app activates, the Space changes, or the
        // display layout changes.
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        addObserver(workspaceCenter, NSWorkspace.didActivateApplicationNotification) { [weak self] in
            self?.scheduleRefresh()
        }
        addObserver(workspaceCenter, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in
            self?.scheduleRefresh()
        }
        addObserver(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            self?.scheduleRefresh()
        }

        // AX doesn't always report a window closing when its whole app
        // quits, which would leave an orphaned overlay on screen.
        let terminateToken = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                if let pid { self?.clearSessions(forPID: pid) }
            }
        }
        observers.append((workspaceCenter, terminateToken))

        AXObserverPool.shared.onFocusChanged = { [weak self] in
            self?.scheduleRefresh()
        }

        if followFocus { ensureTimerRunning() }
    }

    deinit {
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
        timer?.invalidate()
    }

    private func addObserver(_ center: NotificationCenter, _ name: Notification.Name, handler: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        observers.append((center, token))
    }

    // MARK: - Dimming

    /// Dims `window` at the default level, or removes its dim if it already
    /// has one.
    func toggleDim(_ window: ManagedWindow) {
        if sessions[window.windowID] != nil {
            clear(windowID: window.windowID)
        } else {
            setDim(defaultFraction, for: window)
        }
    }

    func setDim(_ fraction: Double, for window: ManagedWindow, refresh: Bool = true, inFocusGroup: Bool = false) {
        guard fraction > 0 else {
            clear(windowID: window.windowID)
            return
        }

        if var session = sessions[window.windowID] {
            session.fraction = fraction
            session.overlay.setFraction(displayedFraction(for: session))
            sessions[window.windowID] = session
            return
        }

        let windowID = window.windowID
        // Created hidden; the first refresh decides whether it's visible.
        let overlay = DimOverlayWindow(axFrame: window.frame, fraction: fraction)
        let tracker = WindowTracker(axElement: window.axElement, pid: window.pid)
        tracker.onChange = { [weak self] in self?.scheduleRefresh() }
        tracker.onDestroyed = { [weak self] in self?.clear(windowID: windowID) }

        sessions[windowID] = Session(window: window, overlay: overlay, tracker: tracker, fraction: fraction, order: nextOrder, isFocusGroup: inFocusGroup)
        nextOrder += 1
        ensureTimerRunning()
        if refresh { refreshAll() }
    }

    func clear(windowID: CGWindowID) {
        guard let session = sessions.removeValue(forKey: windowID) else { return }
        session.tracker.invalidate()
        session.overlay.setShown(false)
        session.overlay.close()
        // A one-shot focus group with nothing left in it is just gone.
        if session.isFocusGroup, !followFocus, pinnedTargetID == nil, focusGroupCount == 0 {
            focusTarget = nil
        }
        stopTimerIfIdle()
    }

    func clearAll() {
        // Focus mode would immediately re-dim everything, so end it too.
        if followFocus { setFollowFocus(false) }
        pinnedTargetID = nil
        for windowID in Array(sessions.keys) {
            clear(windowID: windowID)
        }
        focusTarget = nil
    }

    private func clearSessions(forPID pid: pid_t) {
        for session in Array(sessions.values) where session.window.pid == pid {
            clear(windowID: session.window.windowID)
        }
    }

    /// Sets the default dim level used for newly dimmed windows and applies
    /// it to every window that's currently dimmed, including the focus group.
    func setDefaultFraction(_ fraction: Double) {
        defaultFraction = fraction
        UserDefaults.standard.set(fraction, forKey: DimSettings.fractionKey)
        for session in Array(sessions.values) where !session.isFocusGroup {
            setDim(fraction, for: session.window, refresh: false)
        }
        setFocusFraction(fraction)
    }

    /// Sets the single dim level shared by every window in the focus group.
    func setFocusFraction(_ fraction: Double) {
        focusFraction = fraction
        UserDefaults.standard.set(fraction, forKey: DimSettings.focusFractionKey)
        for session in Array(sessions.values) where session.isFocusGroup {
            setDim(fraction, for: session.window, refresh: false)
        }
    }

    // MARK: - Active dim

    func setActiveDimEnabled(_ enabled: Bool) {
        activeDimEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: DimSettings.activeDimEnabledKey)
        applyDisplayedFractions()
    }

    func setActiveFraction(_ fraction: Double) {
        activeFraction = fraction
        UserDefaults.standard.set(fraction, forKey: DimSettings.activeFractionKey)
        applyDisplayedFractions()
    }

    /// What `session`'s overlay should currently show: the active level if
    /// it's the frontmost window and active dim is on, else its own level.
    private func displayedFraction(for session: Session) -> Double {
        if activeDimEnabled, activeWindowIDs.contains(session.window.windowID) {
            return activeFraction
        }
        return session.fraction
    }

    private func applyDisplayedFractions() {
        for session in sessions.values {
            session.overlay.setFraction(displayedFraction(for: session))
        }
    }

    /// Removes the focus group's dims. Also turns off focus mode, since it
    /// would just recreate them.
    func endFocus() {
        if followFocus {
            setFollowFocus(false)
        } else {
            clearFocusGroup()
        }
    }

    private func clearFocusGroup() {
        pinnedTargetID = nil
        for session in Array(sessions.values) where session.isFocusGroup {
            clear(windowID: session.window.windowID)
        }
        focusTarget = nil
    }

    // MARK: - Pause

    func toggleAllDimming() {
        setPaused(!isPaused)
    }

    /// Hides every active overlay without discarding its session, or
    /// restores them all — a temporary pause rather than clearing state.
    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if !paused {
            // Force focus mode to re-evaluate what changed while paused.
            lastFrontID = nil
        }
        refreshAll()
    }

    // MARK: - Focus

    /// Dims every window in `windows` except `window` itself, and clears
    /// any existing dim on `window`. One-shot: it doesn't follow later
    /// focus changes (see `setFollowFocus`).
    func focus(on window: ManagedWindow, among windows: [ManagedWindow]) {
        // Focus Mode has its own target (whatever's active); a pin only
        // applies when it's off.
        pinnedTargetID = followFocus ? nil : window.windowID
        lastFrontID = nil
        lastOnScreenIDs = []
        lastFocusSync = .distantPast
        applyFocus(on: window, among: windows)
        ensureTimerRunning()
        refreshAll()
    }

    /// Turns focus mode on or off. While on, the active window is kept
    /// clear and every other window — including ones opened later — is
    /// dimmed automatically.
    func setFollowFocus(_ enabled: Bool) {
        guard enabled != followFocus else { return }
        followFocus = enabled
        UserDefaults.standard.set(enabled, forKey: DimSettings.followFocusKey)
        // Focus Mode picks its own target, so any pinned one is dropped.
        pinnedTargetID = nil
        if enabled {
            lastFrontID = nil
            lastOnScreenIDs = []
            lastFocusSync = .distantPast
            ensureTimerRunning()
            refreshAll()
        } else {
            clearFocusGroup()
            stopTimerIfIdle()
        }
    }

    /// Windows whose frame (nearly) matches `window`'s are skipped rather
    /// than dimmed: this naturally excludes the extra AXUIElement windows
    /// some apps expose for background tabs/dialogs, which share the same
    /// on-screen frame as their app's visible window and would otherwise
    /// get dimmed in a way indistinguishable from dimming `window` itself.
    /// Windows that merely overlap are dimmed normally; occlusion handling
    /// keeps whichever is in front visible.
    private func applyFocus(on window: ManagedWindow, among windows: [ManagedWindow]) {
        focusTarget = window
        for other in windows where other.windowID != window.windowID {
            if other.frame.isApproximatelyEqual(to: window.frame, tolerance: 2) {
                // Only drop ghost windows that belong to the focus group;
                // a window the user dimmed by hand stays as it was.
                if sessions[other.windowID]?.isFocusGroup == true {
                    clear(windowID: other.windowID)
                }
            } else if sessions[other.windowID] == nil {
                setDim(focusFraction, for: other, refresh: false, inFocusGroup: true)
            }
        }
        // The window being kept clear leaves the group, even if it was a
        // member a moment ago.
        clear(windowID: window.windowID)
        // clear() resets the target when the group empties; keep it.
        focusTarget = window
    }

    private func syncFocusMode(frontID: CGWindowID?) {
        lastFocusSync = .now
        guard let frontID else { return }
        // A pinned target that's been closed ends the focus group; there's
        // nothing left to keep clear.
        if pinnedTargetID != nil, let target = focusTarget, !WindowEnumerator.isAlive(target.axElement) {
            clearFocusGroup()
            stopTimerIfIdle()
            return
        }
        let windows = WindowEnumerator.enumerate()
        // The front window might not be a standard window (a panel, say);
        // leave the current state alone rather than dim everything.
        guard let front = windows.first(where: { $0.windowID == frontID }) else { return }
        applyFocus(on: front, among: windows)
    }

    // MARK: - Refresh

    /// Coalesces bursts of triggers (AX events arrive in floods while a
    /// window is dragged) into a single refresh on the next run-loop turn.
    private func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshScheduled = false
                self?.refreshAll()
            }
        }
    }

    private func refreshAll() {
        if isPaused {
            for session in sessions.values { session.overlay.setShown(false) }
            return
        }
        guard !sessions.isEmpty || followFocus || pinnedTargetID != nil else {
            stopTimerIfIdle()
            return
        }

        let snapshot = WindowSnapshot.capture()
        updateActiveWindows(snapshot)
        var changed = applySnapshot(snapshot)

        if followFocus || pinnedTargetID != nil {
            // Focus Mode keeps clear whatever's frontmost; a pinned target
            // stays clear no matter what's active.
            let front = followFocus ? focusedWindowID : pinnedTargetID
            let onScreen = snapshot.windowIDs(excludingPID: ownPID)
            // Re-sync when the active window or the window set changes, and
            // periodically as a backstop: a brand-new window can show up in
            // the window server a moment before AX lists it.
            if front != lastFrontID
                || onScreen != lastOnScreenIDs
                || Date.now.timeIntervalSince(lastFocusSync) > Self.focusResyncInterval {
                lastFrontID = front
                lastOnScreenIDs = onScreen
                syncFocusMode(frontID: front)
                changed = applySnapshot(snapshot) || changed
            }
        }

        if changed { lastChange = .now }
        // Poll fast while things are visibly moving (a drag) so the overlay
        // tracks the window smoothly, and drop back to a lazy poll when idle.
        setPollInterval(Date.now.timeIntervalSince(lastChange) < 0.5 ? Self.activeInterval : Self.idleInterval)
    }

    /// Works out which window is active by asking the frontmost app which
    /// one has focus, falling back to the topmost on-screen window only if
    /// the app doesn't answer. (Topmost alone is wrong: hover popups like
    /// tab previews sit above the real window without being active.)
    private func updateActiveWindows(_ snapshot: WindowSnapshot) {
        guard let app = NSWorkspace.shared.frontmostApplication,
              // Our own menu being open doesn't change which window is active.
              app.processIdentifier != ownPID else { return }

        if let ids = WindowEnumerator.activeWindowIDs(pid: app.processIdentifier) {
            activeWindowIDs = ids.all
            focusedWindowID = ids.focused
        } else {
            let front = snapshot.frontmostWindowID(excludingPID: ownPID)
            activeWindowIDs = front.map { [$0] } ?? []
            focusedWindowID = front
        }
    }

    /// Brings every overlay in line with `snapshot`. Returns whether any
    /// overlay's frame or clipping changed.
    private func applySnapshot(_ snapshot: WindowSnapshot) -> Bool {
        var changed = false
        let checkAlive = Date.now.timeIntervalSince(lastAliveCheck) > 1
        var didCheckAlive = false

        for session in Array(sessions.values) {
            let id = session.window.windowID
            guard let frame = snapshot.frame(of: id), let above = snapshot.framesAbove(id) else {
                // Not on the active Space's screen: minimized, hidden app,
                // another Space, or closed. Hide rather than show a dim
                // over nothing, and occasionally confirm it still exists.
                session.overlay.setShown(false)
                if checkAlive {
                    didCheckAlive = true
                    if !WindowEnumerator.isAlive(session.window.axElement) {
                        clear(windowID: id)
                    }
                }
                continue
            }

            if session.overlay.syncFrame(to: frame) { changed = true }
            if session.overlay.updateOcclusion(against: above) { changed = true }
            session.overlay.setFraction(displayedFraction(for: session))
            session.overlay.setShown(true)
        }

        if didCheckAlive { lastAliveCheck = .now }
        return changed
    }

    // MARK: - Polling

    /// AX notifications and activation events are the fast path for
    /// reacting to a window changing, but some apps don't post them
    /// reliably, and a window can be uncovered by simply dragging another
    /// one away with no focus change at all. A short poll is the only way to
    /// guarantee the dim doesn't stay clipped around a window that's no
    /// longer there. .common mode keeps it firing during live drags.
    private func ensureTimerRunning() {
        guard timer == nil else { return }
        startTimer(interval: Self.idleInterval)
    }

    private func setPollInterval(_ interval: TimeInterval) {
        guard timer != nil, interval != currentInterval else { return }
        startTimer(interval: interval)
    }

    private func startTimer(interval: TimeInterval) {
        timer?.invalidate()
        let newTimer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAll()
            }
        }
        newTimer.tolerance = interval * 0.2
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
        currentInterval = interval
    }

    private func stopTimerIfIdle() {
        guard sessions.isEmpty, !followFocus, pinnedTargetID == nil else { return }
        timer?.invalidate()
        timer = nil
        currentInterval = 0
    }
}
