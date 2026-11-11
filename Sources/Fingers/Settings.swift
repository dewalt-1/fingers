import Foundation

/// The four output switches. The raw value is the name a switch is saved under, and also the
/// name the window's page uses for it (`data-key` in index.html), so the two can't drift apart.
enum Setting: String, CaseIterable {
    case osc, oscBroadcast, midi, web

    /// Everything starts on except broadcasting, which makes macOS ask for local-network permission.
    var defaultValue: Bool { self != .oscBroadcast }
}

/// The saved switches. They live in UserDefaults, so they survive a relaunch. Main thread only.
struct Settings {
    private let defaults = UserDefaults.standard

    init() {
        var initial: [String: Any] = [:]
        for setting in Setting.allCases { initial[setting.rawValue] = setting.defaultValue }
        defaults.register(defaults: initial)
    }

    func isOn(_ setting: Setting) -> Bool { defaults.bool(forKey: setting.rawValue) }

    func flip(_ setting: Setting) { defaults.set(!isOn(setting), forKey: setting.rawValue) }
}
