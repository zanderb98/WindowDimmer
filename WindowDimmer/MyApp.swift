import SwiftUI

@main
struct MyApp: App {
    @State private var dimController: DimController
    private let rightClickMonitor: MenuBarRightClickMonitor
    private let hotkeys: [GlobalHotkey]

    init() {
        LaunchAtLogin.enableByDefaultOnFirstLaunch()

        let controller = DimController()
        _dimController = State(initialValue: controller)

        // Right-clicking the menu bar icon and ⌃⌥⌘D both toggle the pause.
        rightClickMonitor = MenuBarRightClickMonitor {
            controller.toggleAllDimming()
        }
        hotkeys = [
            .controlOptionCommand(GlobalHotkey.keyD) {
                controller.toggleAllDimming()
            },
            .controlOptionCommand(GlobalHotkey.keyF) {
                controller.setFollowFocus(!controller.followFocus)
            }
        ]
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView(dimController: dimController)
        } label: {
            MenuBarIcon(isPaused: dimController.isPaused)
        }
        .menuBarExtraStyle(.window)
    }
}
