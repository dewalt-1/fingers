import AppKit

/// Decides when the trackpads need reconnecting, and asks for it by calling `reconnect`.
///
/// Trackpads stop reporting across sleep, and right after waking they aren't ready yet, so an
/// immediate reconnect silently gets nothing. So they're stopped before sleep, then reconnected
/// a moment after any kind of wake (system, screens on lid open, user switch, unlock).
/// A trackpad being plugged in or removed (a Magic Trackpad) also asks for a rescan.
///
/// Main thread only.
final class TrackpadWatcher {
    private let reconnect: () -> Void
    private var pending: [DispatchWorkItem] = []
    /// Until when a reconnect is already on its way, so a plug-in signal doesn't add another.
    private var busyUntil = Date.distantPast

    init(touch: TouchInput, reconnect: @escaping () -> Void) {
        self.reconnect = reconnect

        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            touch.stopDevices()
        }
        let wakes = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification]
        for name in wakes {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.woke() }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.woke() }

        touch.onDevicesChanged = { [weak self] in self?.devicesChanged() }
    }

    /// Several wake signals arrive for one wake; they collapse into one reconnect at 1 s,
    /// plus a second at 4 s in case the trackpad still wasn't ready.
    private func woke() {
        schedule(after: [1, 4])
    }

    /// Rescan shortly, unless a wake is already about to do it.
    private func devicesChanged() {
        guard Date() > busyUntil else { return }
        schedule(after: [1])
    }

    private func schedule(after delays: [Double]) {
        pending.forEach { $0.cancel() }
        pending = delays.map { delay in
            let work = DispatchWorkItem { [weak self] in self?.reconnect() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
        busyUntil = Date().addingTimeInterval(delays.max() ?? 0)
    }
}
