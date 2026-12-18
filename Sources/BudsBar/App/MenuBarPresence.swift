import AppKit
import SwiftUI

/// Decides when the menu bar item is shown while "show only when connected"
/// is on. The item is also revealed for a while when the user opens the app
/// by hand (fresh launch that is not a login item, or opening it again from
/// Finder or Spotlight), so the app can always be reached.
@MainActor
final class MenuBarPresence: ObservableObject {
    static let shared = MenuBarPresence()

    /// How long a manual open keeps the item visible.
    static let revealSeconds: Double = 60

    @Published private(set) var isRevealed = false
    private var hideWork: DispatchWorkItem?

    func reveal(for seconds: Double = MenuBarPresence.revealSeconds) {
        isRevealed = true
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.isRevealed = false }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Login items are launched with the "launched as login item" flag in
        // the open-application Apple event; anything else is a manual launch.
        let event = NSAppleEventManager.shared().currentAppleEvent
        let asLoginItem = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
        Log.file("app", "launched \(asLoginItem ? "as login item" : "manually")")
        if !asLoginItem {
            MainActor.assumeIsolated { MenuBarPresence.shared.reveal() }
        }
    }

    /// Opening the running app again (Finder, Spotlight, Launchpad) shows
    /// the menu bar item and the Settings window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            MenuBarPresence.shared.reveal()
            SettingsWindow.open(using: nil)
        }
        return false
    }
}
