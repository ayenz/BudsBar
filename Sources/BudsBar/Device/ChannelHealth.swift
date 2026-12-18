import Foundation

/// Decides when the RFCOMM control channel is dead although IOBluetooth
/// still reports it open (observed after re-pairing the earbuds, or when the
/// earbuds switch to call audio): reads keep timing out.
///
/// Only armed after the initial read of a connection succeeded. During the
/// initial read a missing reply means "feature not supported", not a dead
/// channel. Write timeouts never count (some writes are not acknowledged);
/// write *failures* are handled by the transport directly.
///
/// Pure logic, unit-tested; `BudsClient` feeds it.
struct ChannelHealth: Equatable {
    /// Consecutive read attempts without a reply (retries included) after
    /// which the channel is reopened. With the default 2 retries this is one
    /// read that failed completely.
    static let maxConsecutiveTimeouts = 3

    /// Timeouts count only while armed.
    private(set) var armed = false
    private(set) var consecutiveTimeouts = 0

    /// The initial read finished: from now on timeouts point to a dead channel.
    mutating func arm() {
        armed = true
        consecutiveTimeouts = 0
    }

    /// New channel (or none): back to the initial-read rules.
    mutating func reset() {
        armed = false
        consecutiveTimeouts = 0
    }

    /// Any frame arrived: the channel is alive.
    mutating func frameReceived() {
        consecutiveTimeouts = 0
    }

    /// A read attempt timed out. Returns true when the channel should be
    /// treated as dead (the counter starts over).
    mutating func readTimedOut() -> Bool {
        guard armed else { return false }
        consecutiveTimeouts += 1
        guard consecutiveTimeouts >= Self.maxConsecutiveTimeouts else { return false }
        consecutiveTimeouts = 0
        return true
    }
}
