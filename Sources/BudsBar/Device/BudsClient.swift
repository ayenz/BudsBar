import Foundation

/// Request/response layer on top of `RFCOMMTransport`.
///
/// Replies carry no sequence number, so they are matched by command id.
/// Requests are serialized (one in flight at a time), which also keeps the
/// read-after-write order intact. Frames nobody waits for are delivered to
/// `onNotification`.
@MainActor
final class BudsClient {
    enum ClientError: Error, LocalizedError {
        case timeout(CommandID)
        case writeRejected(CommandID)

        var errorDescription: String? {
            switch self {
            case .timeout(let id): "No reply to \(id)"
            case .writeRejected(let id): "Device rejected \(id)"
            }
        }
    }

    let transport: RFCOMMTransport
    var onNotification: ((Packet) -> Void)?

    private var decoder = FrameDecoder()
    private var waiters: [CommandID: (token: Int, cont: CheckedContinuation<Packet, Error>)] = [:]
    private var nextToken = 0
    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    /// Detects a channel that stopped answering (see `ChannelHealth`).
    private var health = ChannelHealth()

    init(transport: RFCOMMTransport) {
        self.transport = transport
        transport.onData = { [weak self] data in self?.receive(data) }
    }

    /// Clears partial frames and fails in-flight requests (on reconnect).
    func reset() {
        decoder.reset()
        health.reset()
        for (id, w) in waiters { w.cont.resume(throwing: ClientError.timeout(id)) }
        waiters.removeAll()
    }

    /// The initial read of this connection is done: from now on repeated
    /// read timeouts reopen the channel instead of meaning "unsupported".
    func armHealthCheck() {
        health.arm()
    }

    // MARK: Requests

    /// Sends a read request and returns the reply with the same command id.
    /// Retries on timeout (the device sometimes drops requests right after connect).
    func read(_ request: Packet, timeout: TimeInterval = 3, retries: Int = 2) async throws -> Packet {
        var attempt = 0
        while true {
            do {
                return try await exchange(request, expect: request.id, timeout: timeout)
            } catch ClientError.timeout(let id) {
                if health.readTimedOut() {
                    Log.proto.error("No reply to \(ChannelHealth.maxConsecutiveTimeouts) reads in a row; reopening the control channel")
                    Log.file("proto", "no reply to \(ChannelHealth.maxConsecutiveTimeouts) reads in a row (\(id)); reopening the control channel")
                    transport.channelDead(reason: "read timeouts")
                    throw ClientError.timeout(id)
                }
                guard attempt < retries else { throw ClientError.timeout(id) }
                attempt += 1
                Log.proto.info("Retrying \(id.description, privacy: .public) (\(attempt))")
                Log.file("proto", "retry \(id) (\(attempt))")
            }
        }
    }

    /// Sends a write and waits briefly for its acknowledgement. A missing ACK
    /// is not an error (some writes are not acknowledged); callers re-read.
    func write(_ request: Packet, timeout: TimeInterval = 2) async throws {
        do {
            let ack = try await exchange(request, expect: request.id, timeout: timeout)
            if WriteStatus.isError(ack) { throw ClientError.writeRejected(request.id) }
        } catch ClientError.timeout {
            Log.proto.info("No ACK for \(request.id.description, privacy: .public)")
            Log.file("proto", "no ACK for \(request.id)")
        }
    }

    private func exchange(_ request: Packet, expect: CommandID, timeout: TimeInterval) async throws -> Packet {
        await acquire()
        defer { release() }

        let bytes = request.encoded()
        Log.proto.debug("TX \(Hex.string(bytes), privacy: .public)")
        Log.file("tx", "\(Hex.string(bytes))  (\(request))")

        nextToken += 1
        let token = nextToken
        return try await withCheckedThrowingContinuation { cont in
            waiters[expect] = (token, cont)
            Task { [weak self] in
                do {
                    try await self?.transport.send(Data(bytes))
                } catch {
                    self?.fail(expect, token: token, error: error)
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.fail(expect, token: token, error: ClientError.timeout(expect))
            }
        }
    }

    private func fail(_ id: CommandID, token: Int, error: Error) {
        guard let w = waiters[id], w.token == token else { return }
        waiters[id] = nil
        w.cont.resume(throwing: error)
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { queue.append($0) }
    }

    private func release() {
        if queue.isEmpty {
            busy = false
        } else {
            queue.removeFirst().resume()
        }
    }

    // MARK: Receiving

    private func receive(_ data: Data) {
        for packet in decoder.feed(data) {
            health.frameReceived()
            Log.proto.debug("RX \(Hex.string(packet.encoded()), privacy: .public)")
            if packet.id != Cmd.logPush {
                Log.file("rx", "\(Hex.string(packet.encoded()))  (\(packet))")
            }
            if let w = waiters.removeValue(forKey: packet.id) {
                w.cont.resume(returning: packet)
            } else {
                onNotification?(packet)
            }
        }
    }
}
