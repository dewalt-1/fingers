import AppKit
import Carbon.HIToolbox

/// While on, the trackpad only plays: the cursor stays put and clicks, scrolls and
/// gestures are swallowed, so fingers on the pad can't disturb the code editor.
/// The keyboard keeps working.
///
/// A frozen cursor needs a way out that can't fail, so there are two, and the mode
/// refuses to switch on unless at least one of them works:
///   1. the global ⌃⌥⌘T hot key (registered in AppDelegate), and
///   2. the event tap below, which watches the keyboard for ⌃⌥⌘T itself.
///
/// Swallowing events needs an event tap, which macOS only allows with Accessibility permission.
final class PerformanceMode {
    static let shortcut = "⌃⌥⌘T"

    private(set) var isOn = false
    /// Why it couldn't switch on, in words for the window and menu. Nil when there's nothing to say.
    private(set) var problem: String?
    /// Set by AppDelegate: whether macOS accepted the global ⌃⌥⌘T hot key.
    var hotKeyRegistered = true
    var onChange: ((Bool) -> Void)?

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var frozenAt = CGPoint.zero
    private var lastToggle = Date.distantPast

    /// Mouse, scroll and trackpad-gesture event types to block.
    /// Numbers above 22 are NSEvent gesture types that CGEventType doesn't name.
    private static let blocked: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 22, 25, 26, 27, 18, 19, 20, 29, 30, 31, 32, 34]

    func toggle() {
        // One key press can arrive twice (the hot key and the tap's own watch); count it once.
        guard Date().timeIntervalSince(lastToggle) > 0.3 else { return }
        lastToggle = Date()
        if isOn { turnOff() } else { turnOn() }
    }

    /// Returns false when it couldn't switch on: Accessibility isn't granted yet (macOS then
    /// asks for it), or there would be no working shortcut to switch it back off.
    @discardableResult
    func turnOn() -> Bool {
        guard !isOn else { return true }
        problem = nil
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        guard AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) else {
            onChange?(false)
            return false
        }

        // Prefer a tap that also sees key presses, so it can catch ⌃⌥⌘T on its own.
        let mouseMask = PerformanceMode.blocked.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1)) }
        let keyMask = CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)
        var watchesKeys = true
        var candidate = makeTap(mouseMask | keyMask)
        if candidate == nil {
            watchesKeys = false
            candidate = makeTap(mouseMask)
        }
        guard let tap = candidate, watchesKeys || hotKeyRegistered else {
            if let candidate { CFMachPortInvalidate(candidate) }
            problem = candidate == nil
                ? "macOS wouldn't let Fingers block the trackpad"
                : "the \(PerformanceMode.shortcut) shortcut is taken by another app, so there'd be no way back out"
            onChange?(false)
            return false
        }

        frozenAt = CGEvent(source: nil)?.location ?? .zero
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
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        tapSource = nil
        isOn = false
        onChange?(false)
    }

    private func makeTap(_ mask: CGEventMask) -> CFMachPort? {
        CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: PerformanceMode.handle,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
    }

    /// Runs for every event the tap asked for. Returning nil drops the event.
    private static let handle: CGEventTapCallBack = { _, type, event, userInfo in
        let mode = Unmanaged<PerformanceMode>.fromOpaque(userInfo!).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches slow taps off; switch it straight back on.
            if let tap = mode.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        case .keyDown:
            // Every key passes through untouched, except ⌃⌥⌘T, which switches the mode off.
            let wanted: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
            let isShortcut = event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_T)
                && event.flags.isSuperset(of: wanted)
                && event.getIntegerValueField(.keyboardEventAutorepeat) == 0
            guard isShortcut else { return Unmanaged.passUnretained(event) }
            DispatchQueue.main.async { mode.toggle() }
            return nil
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            CGWarpMouseCursorPosition(mode.frozenAt)
            return nil
        default:
            return nil
        }
    }
}
