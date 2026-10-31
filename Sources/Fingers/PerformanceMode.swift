import AppKit

/// While on, the trackpad only plays: the cursor stays put and clicks, scrolls and
/// gestures are swallowed, so fingers on the pad can't disturb the code editor.
/// The keyboard keeps working. Toggled with ⌃⌥⌘T (registered in AppDelegate), which
/// still works while the mouse is frozen, so it's always the way back out.
///
/// Swallowing events needs an event tap, which macOS only allows with Accessibility permission.
final class PerformanceMode {
    static let shortcut = "⌃⌥⌘T"

    private(set) var isOn = false
    var onChange: ((Bool) -> Void)?

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var frozenAt = CGPoint.zero

    /// Mouse, scroll and trackpad-gesture event types to block.
    /// Numbers above 22 are NSEvent gesture types that CGEventType doesn't name.
    private static let blocked: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 22, 25, 26, 27, 18, 19, 20, 29, 30, 31, 32, 34]

    func toggle() {
        if isOn { turnOff() } else { turnOn() }
    }

    /// Returns false (and asks macOS for permission) when Accessibility isn't granted yet.
    @discardableResult
    func turnOn() -> Bool {
        guard !isOn else { return true }
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) else {
            onChange?(false)
            return false
        }

        frozenAt = CGEvent(source: nil)?.location ?? .zero
        let mask = PerformanceMode.blocked.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1)) }
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: PerformanceMode.handle, userInfo: me
        ) else {
            onChange?(false)
            return false
        }

        self.tap = tap
        tapSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), tapSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isOn = true
        onChange?(true)
        return true
    }

    func turnOff() {
        guard isOn else { return }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        isOn = false
        onChange?(false)
    }

    /// Runs for every blocked event. Returning nil drops it.
    private static let handle: CGEventTapCallBack = { _, type, event, userInfo in
        let mode = Unmanaged<PerformanceMode>.fromOpaque(userInfo!).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches slow taps off; switch it straight back on.
            if let tap = mode.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            CGWarpMouseCursorPosition(mode.frozenAt)
            return nil
        default:
            return nil
        }
    }
}
