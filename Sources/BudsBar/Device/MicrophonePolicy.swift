import Foundation

/// Decides whether BudsBar moves the default input away from the earbuds'
/// microphone ("Use Mac microphone").
///
/// Why: when the earbuds connect, macOS makes their microphone the default
/// input. As soon as any app opens the default input, macOS switches the
/// earbuds from A2DP (stereo, 44.1/48 kHz) to HFP (mono, 16 kHz call audio),
/// and on some FreeBuds the audio then goes silent. Keeping the Mac's
/// built-in microphone as default input avoids that.
///
/// The rule:
/// - Only act when the earbuds' microphone *just became* the default input
///   because of the system: within `systemWindow` seconds of an earbuds
///   connect, an audio device-list change, an app launch / option turned on,
///   or BudsBar's own previous automatic switch (macOS sometimes reverts it
///   right away).
/// - Any other change to the earbuds' microphone is a manual choice (e.g. in
///   System Settings → Sound). It is respected until the earbuds reconnect.
/// - At most `maxSwitchesInWindow` automatic switches per window, so BudsBar
///   never fights another process that keeps selecting the earbuds.
/// - The default output device is never changed.
///
/// Pure logic with caller-supplied monotonic timestamps (seconds), so it can
/// be unit-tested; `InputDeviceGuard` drives it with CoreAudio events.
enum MicrophonePolicy {
    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// Make the built-in microphone the default input.
        case switchToBuiltIn
        /// The earbuds' microphone was chosen by the user: remember that and
        /// leave it until the next reconnect.
        case respectUserChoice
        /// Would switch, but this Mac has no built-in microphone.
        case noBuiltInMicrophone
        /// Would switch, but BudsBar already switched too often just now.
        case gaveUp
    }

    /// A change within this many seconds of a system event counts as made by
    /// the system rather than the user.
    static let systemWindow: TimeInterval = 5
    static let maxSwitchesInWindow = 3

    struct Input: Equatable {
        /// "Use Mac microphone" is on.
        var enabled: Bool
        /// The default input is the selected earbuds' microphone.
        var inputIsEarbuds: Bool
        /// A built-in microphone exists.
        var builtInAvailable: Bool
        /// The user picked the earbuds' microphone since the last reconnect.
        var userChoseEarbuds: Bool
        /// Time of the last connect / device-list change / launch event.
        var lastSystemEvent: TimeInterval?
        /// Time of BudsBar's last automatic switch.
        var lastAutoSwitch: TimeInterval?
        /// Automatic switches since the last system event.
        var switchesSinceEvent: Int
        var now: TimeInterval
    }

    static func decide(_ i: Input) -> Action {
        guard i.enabled, i.inputIsEarbuds, !i.userChoseEarbuds else { return .none }
        func recent(_ t: TimeInterval?) -> Bool { t.map { i.now - $0 <= systemWindow } ?? false }
        guard recent(i.lastSystemEvent) || recent(i.lastAutoSwitch) else { return .respectUserChoice }
        guard i.builtInAvailable else { return .noBuiltInMicrophone }
        guard i.switchesSinceEvent < maxSwitchesInWindow else { return .gaveUp }
        return .switchToBuiltIn
    }
}
