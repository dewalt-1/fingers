import Carbon.HIToolbox

/// Global keyboard shortcuts that work from any app, without any permission.
/// Uses Carbon's RegisterEventHotKey, which is old but still the reliable way to do this.
final class HotKeys {
    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var handlerInstalled = false

    /// `key` is a virtual key code such as kVK_ANSI_T. All shortcuts use ⌃⌥⌘.
    /// Returns false when macOS refused the shortcut, so callers that depend on it can tell.
    @discardableResult
    func register(_ key: Int, action: @escaping () -> Void) -> Bool {
        installHandler()
        let id = UInt32(actions.count + 1)
        actions[id] = action
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x4649_4E47), id: id)  // "FING"
        let status = RegisterEventHotKey(UInt32(key), UInt32(cmdKey | optionKey | controlKey),
                                         hotKeyID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
        return status == noErr
    }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let keys = Unmanaged<HotKeys>.fromOpaque(userData!).takeUnretainedValue()
            if let action = keys.actions[id.id] {
                DispatchQueue.main.async(execute: action)
            }
            return noErr
        }, 1, &spec, me, nil)
    }
}
