import Foundation

/// Earbud settings the device forgets on reconnect. BudsBar remembers the
/// user's last explicit choice per device and writes it back after connecting.
enum RememberedSetting: String, CaseIterable {
    case lowLatency
}

/// What to do with a remembered setting after the initial read.
enum RestoreAction<Value: Equatable>: Equatable {
    case none
    case write(Value)
}

enum SettingRestore {
    /// Decides whether a remembered value has to be written back.
    /// - Parameters:
    ///   - remembered: the user's last explicit choice, nil if none.
    ///   - device: the value the device reports, nil if unsupported or unread.
    ///   - enabled: the "restore on connect" option.
    static func action<Value: Equatable>(remembered: Value?, device: Value?, enabled: Bool) -> RestoreAction<Value> {
        guard enabled, let remembered, let device, remembered != device else { return .none }
        return .write(remembered)
    }
}

/// Stores remembered values in UserDefaults, keyed per setting and device.
struct RememberedSettingsStore {
    var defaults: UserDefaults = .standard

    static func key(_ setting: RememberedSetting, address: String) -> String {
        "remembered.\(setting.rawValue).\(address.lowercased())"
    }

    func bool(_ setting: RememberedSetting, address: String) -> Bool? {
        defaults.object(forKey: Self.key(setting, address: address)) as? Bool
    }

    func set(_ value: Bool, _ setting: RememberedSetting, address: String) {
        defaults.set(value, forKey: Self.key(setting, address: address))
    }
}
