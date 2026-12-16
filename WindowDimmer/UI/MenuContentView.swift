import SwiftUI

struct MenuContentView: View {
    private static let windowRowHeight: CGFloat = 34
    private static let dimmedRowHeight: CGFloat = 44

    @Bindable var dimController: DimController
    @State private var isTrusted = AccessibilityPermission.isTrusted()
    @State private var availableWindows: [ManagedWindow] = []
    @State private var launchAtLogin = LaunchAtLogin.isEnabled

    var body: some View {
        Group {
            if isTrusted {
                mainContent
            } else {
                permissionPrompt
            }
        }
        .frame(width: 340)
        // Lives only while the menu is open. Keeps the window list fresh
        // (apps open and close windows while it's showing) and notices the
        // moment Accessibility access is granted.
        .task {
            var isFirstPass = true
            while !Task.isCancelled {
                isTrusted = AccessibilityPermission.isTrusted()
                if isTrusted, isFirstPass || NSApp.isActive {
                    refreshWindows()
                }
                isFirstPass = false
                try? await Task.sleep(for: .seconds(isTrusted ? 2 : 1))
            }
        }
    }

    // MARK: - Permission

    private var permissionPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Accessibility Access Needed")
                .font(.headline)
            Text("Window Dimmer needs Accessibility access to find and track other apps' windows.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Grant Access…") {
                _ = AccessibilityPermission.isTrusted(prompt: true)
                AccessibilityPermission.openSystemSettings()
            }
            .buttonStyle(.borderedProminent)
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Main content

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            controlsCard
            if !dimController.sessions.isEmpty || dimController.focusTarget != nil {
                dimmedSection
            }
            windowsSection
            footer
        }
        .padding(14)
    }

    private var statusText: String {
        let count = dimController.individualSessions.count
        if dimController.isPaused { return "Paused" }
        if dimController.followFocus { return "Focus Mode on" }
        if let target = dimController.focusTarget { return "Focused on \(target.title)" }
        if count == 0 { return "Nothing dimmed" }
        return count == 1 ? "1 window dimmed" : "\(count) windows dimmed"
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.fill")
                .font(.title2)
                .foregroundStyle(dimController.isPaused ? Color.secondary : Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Window Dimmer")
                    .font(.headline)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                dimController.toggleAllDimming()
            } label: {
                Image(systemName: dimController.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 16, height: 16)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .help(dimController.isPaused ? "Resume dimming (⌃⌥⌘D)" : "Pause dimming (⌃⌥⌘D)")
        }
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sun.min")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(
                        get: { dimController.defaultFraction },
                        set: { dimController.setDefaultFraction($0) }
                    ),
                    in: 0.1...0.95
                )
                Image(systemName: "moon.fill")
                    .foregroundStyle(.secondary)
                Text("\(Int(dimController.defaultFraction * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            .help("Dim level for new and existing dimmed windows")

            Toggle(isOn: Binding(
                get: { dimController.activeDimEnabled },
                set: { dimController.setActiveDimEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Different when active")
                    Text("Dim a window differently while it's in front")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            if dimController.activeDimEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "macwindow")
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { dimController.activeFraction },
                            set: { dimController.setActiveFraction($0) }
                        ),
                        in: 0...0.95
                    )
                    Text("\(Int(dimController.activeFraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                .help("Dim level for a dimmed window while it's the active one")
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var dimmedSection: some View {
        let sessions = dimController.individualSessions
        let dimmedWindows = sessions.map(\.window)
        let rowCount = sessions.count + (dimController.focusTarget == nil ? 0 : 1)
        return VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Dimmed")
            ScrollView {
                VStack(spacing: 2) {
                    if let target = dimController.focusTarget {
                        focusGroupRow(target: target)
                    }
                    ForEach(sessions, id: \.window.windowID) { session in
                        sessionRow(session, among: dimmedWindows)
                    }
                }
            }
            .frame(height: min(CGFloat(rowCount) * Self.dimmedRowHeight, 4 * Self.dimmedRowHeight))
        }
    }

    /// One row standing in for every window dimmed by "all except X", with
    /// a single slider controlling all of their dim levels.
    private func focusGroupRow(target: ManagedWindow) -> some View {
        let others = dimController.focusGroupCount
        return HStack(spacing: 8) {
            // The target app's icon with a scope badge in the bottom right.
            ZStack(alignment: .bottomTrailing) {
                if let icon = target.appIcon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else {
                    Color.clear.frame(width: 18, height: 18)
                }
                Image(systemName: "scope")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 12, height: 12)
                    .background(Circle().fill(Color.accentColor))
                    .offset(x: 4, y: 4)
            }
            .frame(width: 22, height: 22, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 0) {
                Text("All except \(target.title)")
                    .font(.caption)
                    .lineLimit(1)
                Slider(
                    value: Binding(
                        get: { dimController.focusFraction },
                        set: { dimController.setFocusFraction($0) }
                    ),
                    in: 0.05...1
                )
                .controlSize(.small)
            }
            Text("\(Int(dimController.focusFraction * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            Button {
                dimController.endFocus()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Stop focusing")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.dimmedRowHeight)
        .help(others == 1 ? "Dimming 1 other window" : "Dimming \(others) other windows")
    }

    private func sessionRow(_ session: DimController.Session, among dimmedWindows: [ManagedWindow]) -> some View {
        HStack(spacing: 8) {
            appIcon(for: session.window, among: dimmedWindows)
            VStack(alignment: .leading, spacing: 0) {
                Text(session.window.title)
                    .font(.caption)
                    .lineLimit(1)
                Slider(
                    value: Binding(
                        get: { session.fraction },
                        set: { dimController.setDim($0, for: session.window) }
                    ),
                    in: 0.05...1
                )
                .controlSize(.small)
            }
            Text("\(Int(session.fraction * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            Button {
                dimController.clear(windowID: session.window.windowID)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove dim")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.dimmedRowHeight)
    }

    private var windowsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Windows")
            if availableWindows.isEmpty {
                Text("No windows found")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(availableWindows) { window in
                            windowRow(window)
                        }
                    }
                }
                .frame(height: min(CGFloat(availableWindows.count) * Self.windowRowHeight, 6 * Self.windowRowHeight))
            }
        }
    }

    private func windowRow(_ window: ManagedWindow) -> some View {
        let isDimmed = dimController.sessions[window.windowID] != nil
        return HStack(spacing: 8) {
            Button {
                dimController.toggleDim(window)
            } label: {
                HStack(spacing: 8) {
                    appIcon(for: window, among: availableWindows)
                    Text(window.title)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isDimmed {
                        Image(systemName: "moon.fill")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isDimmed ? "Remove dim" : "Dim this window")

            Button {
                dimController.focus(on: window, among: availableWindows)
            } label: {
                Image(systemName: "scope")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Dim every other window, keeping this one clear")
        }
        .padding(.horizontal, 8)
        .frame(height: Self.windowRowHeight)
        .modifier(HoverHighlight())
    }

    private var footer: some View {
        HStack {
            Button("Clear All") { dimController.clearAll() }
                .disabled(dimController.sessions.isEmpty)
            Spacer()
            // Focus Mode is a power feature, so it's just a small toggle
            // here rather than a prominent control.
            Toggle(isOn: Binding(
                get: { dimController.followFocus },
                set: { dimController.setFollowFocus($0) }
            )) {
                Label("Focus Mode", systemImage: "scope")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Dim everything except the active window (⌃⌥⌘F)")
            Menu {
                Toggle("Launch at Login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { newValue in
                        LaunchAtLogin.setEnabled(newValue)
                        launchAtLogin = LaunchAtLogin.isEnabled
                    }
                ))
                Section("Shortcuts") {
                    Text("Pause / Resume: ⌃⌥⌘D")
                    Text("Focus Mode: ⌃⌥⌘F")
                }
                Divider()
                Button("Quit Window Dimmer") { NSApplication.shared.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    // MARK: - Pieces

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 8)
    }

    /// The app's icon, badged with its position (1, 2, 3…) among other
    /// windows of the same app in `windows` when there's more than one —
    /// the only way to tell same-app rows apart.
    private func appIcon(for window: ManagedWindow, among windows: [ManagedWindow]) -> some View {
        let sameApp = windows.filter { $0.appName == window.appName }
        let badge = sameApp.count > 1 ? (sameApp.firstIndex(where: { $0.windowID == window.windowID }) ?? 0) + 1 : nil

        return ZStack(alignment: .bottomTrailing) {
            if let icon = window.appIcon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else {
                Color.clear.frame(width: 18, height: 18)
            }
            if let badge {
                Text("\(badge)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 11.5, height: 11.5)
                    .background(Circle().fill(.white))
                    .offset(x: 4, y: 4)
            }
        }
        .frame(width: 22, height: 22, alignment: .topLeading)
    }

    private func refreshWindows() {
        availableWindows = WindowEnumerator.enumerate()
    }
}

/// Subtle rounded highlight under the pointer, for list rows.
private struct HoverHighlight: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.primary.opacity(isHovering ? 0.08 : 0))
            )
            .onHover { isHovering = $0 }
    }
}
