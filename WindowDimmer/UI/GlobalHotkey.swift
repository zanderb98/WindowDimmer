import Carbon.HIToolbox

/// A system-wide keyboard shortcut. Carbon's RegisterEventHotKey is still
/// the only public way to get one, and it needs no extra permission.
final class GlobalHotkey {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let action: () -> Void

    private static var nextID: UInt32 = 1

    init(keyCode: Int, modifiers: Int, action: @escaping () -> Void) {
        self.action = action

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let hotkey = Unmanaged<GlobalHotkey>.fromOpaque(userData).takeUnretainedValue()
                hotkey.action()
                return noErr
            },
            1,
            &spec,
            refcon,
            &handlerRef
        )

        let id = EventHotKeyID(signature: OSType(0x5744_4D52), id: Self.nextID) // 'WDMR'
        Self.nextID += 1
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    /// ⌃⌥⌘ + `keyCode`.
    static func controlOptionCommand(_ keyCode: Int, action: @escaping () -> Void) -> GlobalHotkey {
        GlobalHotkey(keyCode: keyCode, modifiers: controlKey | optionKey | cmdKey, action: action)
    }

    static let keyD = kVK_ANSI_D
    static let keyF = kVK_ANSI_F
}
