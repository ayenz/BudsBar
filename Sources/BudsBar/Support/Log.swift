import Foundation
import os

/// Loggers for the app (subsystem `my.ayenz.budsbar`).
///
/// Raw frames are logged at debug level; view them with
/// `log stream --level debug --predicate 'subsystem == "my.ayenz.budsbar"'`.
/// When a debug log file is configured (see `DebugOptions`), every message is
/// also appended to that file.
enum Log {
    static let subsystem = "my.ayenz.budsbar"
    static let transport = Logger(subsystem: subsystem, category: "transport")
    static let proto = Logger(subsystem: subsystem, category: "protocol")
    static let model = Logger(subsystem: subsystem, category: "model")
    static let selfTest = Logger(subsystem: subsystem, category: "selftest")

    nonisolated(unsafe) private static var fileHandle: FileHandle?
    private static let lock = NSLock()

    static func setFile(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        lock.withLock { fileHandle = try? FileHandle(forWritingTo: url) }
    }

    static var fileEnabled: Bool { lock.withLock { fileHandle != nil } }

    /// Writes a line to the debug file (if enabled).
    static func file(_ category: String, _ message: String) {
        lock.withLock {
            guard let fileHandle else { return }
            let ts = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                 formatOptions: [.withTime, .withColonSeparatorInTime, .withFractionalSeconds])
            fileHandle.write(Data("\(ts) [\(category)] \(message)\n".utf8))
        }
    }
}
