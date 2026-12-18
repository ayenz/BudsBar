import Foundation

/// Decides when BudsBar may open its RFCOMM control channel to the earbuds.
///
/// When the earbuds connect, macOS first brings up the baseband (ACL) link and
/// then sets up the audio profiles (A2DP, AVRCP, HFP). Opening our RFCOMM
/// channel while that is still in progress can make the profile setup fail:
/// the earbuds stay connected with ACL only and no audio device appears. So
/// after a link-up event the gate waits until macOS has created the audio
/// device for the earbuds, then a short settle delay, before it opens. If no
/// audio device appears in time (e.g. a profile-less connection), it opens
/// anyway so the controls do not stall.
///
/// Pure logic with caller-supplied monotonic timestamps (seconds), so it can
/// be unit-tested; `BudsModel` drives it with link and CoreAudio events.
struct ConnectGate: Equatable {
    enum Phase: Equatable {
        /// No Bluetooth link: the control channel stays closed.
        case linkDown
        /// Link up, but macOS has not created the audio device yet.
        case waitingForAudio(since: TimeInterval)
        /// Audio device present; waiting out the settle delay.
        case settling(until: TimeInterval)
        /// The control channel may open.
        case open
    }

    /// Why the gate opened.
    enum OpenReason: Equatable {
        /// The link and its audio device were already up when BudsBar started
        /// following the earbuds (app launch or device switch).
        case alreadyUp
        /// The audio device appeared and the settle delay passed.
        case audioSettled
        /// No audio device appeared within `audioTimeout`.
        case audioTimeout
    }

    var settleDelay: TimeInterval = 1.5
    var audioTimeout: TimeInterval = 15

    private(set) var phase: Phase = .linkDown
    /// When the link was last reported up.
    private(set) var linkUpAt: TimeInterval?
    /// Why the gate last opened; nil while it is closed.
    private(set) var openReason: OpenReason?

    var isOpen: Bool { phase == .open }

    var isWaitingForAudio: Bool {
        if case .waitingForAudio = phase { return true }
        return false
    }

    /// The link is up. `isEvent` is false when the link was already up when
    /// BudsBar started following the device, true for a real connect.
    mutating func linkUp(at now: TimeInterval, audioPresent: Bool, isEvent: Bool) {
        linkUpAt = now
        openReason = nil
        if audioPresent, !isEvent {
            phase = .open
            openReason = .alreadyUp
        } else if audioPresent {
            phase = .settling(until: now + settleDelay)
        } else {
            phase = .waitingForAudio(since: now)
        }
    }

    mutating func linkDown() {
        phase = .linkDown
        linkUpAt = nil
        openReason = nil
    }

    /// The audio device of the earbuds appeared. Returns true when this
    /// started the settle delay.
    @discardableResult
    mutating func audioAppeared(at now: TimeInterval) -> Bool {
        guard isWaitingForAudio else { return false }
        phase = .settling(until: now + settleDelay)
        return true
    }

    /// When `advance(to:)` has to be called next; nil if no timer is pending.
    var nextDeadline: TimeInterval? {
        switch phase {
        case .waitingForAudio(let since): since + audioTimeout
        case .settling(let until): until
        case .linkDown, .open: nil
        }
    }

    /// Applies elapsed timers. Returns true when the gate opened now.
    @discardableResult
    mutating func advance(to now: TimeInterval) -> Bool {
        switch phase {
        case .waitingForAudio(let since) where now >= since + audioTimeout:
            phase = .open
            openReason = .audioTimeout
            return true
        case .settling(let until) where now >= until:
            phase = .open
            openReason = .audioSettled
            return true
        default:
            return false
        }
    }

    /// Milliseconds since the link came up (for logs).
    func elapsedMilliseconds(at now: TimeInterval) -> Int {
        linkUpAt.map { Int(((now - $0) * 1000).rounded()) } ?? 0
    }
}
