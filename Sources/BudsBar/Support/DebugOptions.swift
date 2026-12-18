import Foundation

/// Hidden debug switches, read from launch arguments or environment:
///
/// - `--debug-log <path>` / `BUDSBAR_DEBUG_LOG=<path>`: append all frames and
///   state changes to a log file.
/// - `--self-test` / `BUDSBAR_SELF_TEST=1`: after the first full read, write a
///   different value to every setting and restore the original, confirming
///   each step by re-reading (see `SelfTest`).
/// - `--quit-after-test`: quit when the self test (or the first read) finishes.
/// - `--render-ui <dir>`: render the popover with sample data to PNG files in
///   `<dir>` and quit (never touches Bluetooth, see `UIPreview`).
/// - `--preview-ui <light|dark>`: show the popover content and the Settings
///   window with sample data for screenshots (never touches Bluetooth).
///   `--settings-tab <general|gestures|about>` picks the Settings tab.
/// - `--simulate-connect`: after the first read, act as if the earbuds had
///   just connected (shows the battery panel). Reads only.
/// - `--simulate-earbuds-input`: a few seconds after launch, act as if the
///   earbuds had just reconnected and make their microphone the default
///   input, to exercise "Use Mac microphone". Never touches Bluetooth.
/// - `--simulate-channel-drop`: after the first read, treat the control
///   channel as dead (closes only BudsBar's RFCOMM channel) to exercise the
///   reopen path.
struct DebugOptions {
    var logPath: String?
    var selfTest = false
    var quitAfter = false
    var renderUIPath: String?
    var previewAppearance: String?
    var settingsTab: String?
    var simulateConnect = false
    var simulateEarbudsInput = false
    var simulateChannelDrop = false

    static let current: DebugOptions = {
        var o = DebugOptions()
        let args = CommandLine.arguments
        let env = ProcessInfo.processInfo.environment
        if let i = args.firstIndex(of: "--debug-log"), i + 1 < args.count { o.logPath = args[i + 1] }
        if o.logPath == nil { o.logPath = env["BUDSBAR_DEBUG_LOG"] }
        o.selfTest = args.contains("--self-test") || env["BUDSBAR_SELF_TEST"] == "1"
        o.quitAfter = args.contains("--quit-after-test")
        func value(_ name: String) -> String? {
            guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        o.renderUIPath = value("--render-ui")
        o.previewAppearance = value("--preview-ui")
        o.settingsTab = value("--settings-tab")
        o.simulateConnect = args.contains("--simulate-connect")
        o.simulateEarbudsInput = args.contains("--simulate-earbuds-input")
        o.simulateChannelDrop = args.contains("--simulate-channel-drop")
        return o
    }()

    var isActive: Bool { logPath != nil || selfTest }

    /// True when the app runs with sample data instead of the earbuds.
    var usesSampleData: Bool { renderUIPath != nil || previewAppearance != nil }
}
