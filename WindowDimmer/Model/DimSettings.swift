import Foundation
import ServiceManagement

/// Keys and defaults for the few user preferences that persist across
/// launches. Views bind to these via UserDefaults; DimController reads and
/// writes them through its own methods so UI and model stay in sync.
enum DimSettings {
    static let fractionKey = "defaultDimFraction"
    static let focusFractionKey = "focusGroupFraction"
    static let activeDimEnabledKey = "activeDimEnabled"
    static let activeFractionKey = "activeDimFraction"
    static let fallbackActiveFraction = 0.25
    static let followFocusKey = "followFocus"
    static let fallbackFraction = 0.65
}

/// Thin wrapper over SMAppService for the "Launch at Login" toggle.
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private static let didApplyDefaultKey = "didApplyLaunchAtLoginDefault"

    /// Turns Launch at Login on the first time the app ever runs. It's
    /// recorded so that if the user later switches it off, it stays off.
    static func enableByDefaultOnFirstLaunch() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: didApplyDefaultKey) else { return }
        defaults.set(true, forKey: didApplyDefaultKey)
        setEnabled(true)
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // The caller re-reads `isEnabled`, so a failed change simply
            // leaves the toggle showing the real state.
        }
    }
}
