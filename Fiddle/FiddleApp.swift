import SwiftUI
import Sparkle

@main
struct FiddleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Observed at the scene level so the MenuBarExtra label re-renders when the
    // run status flips (a nested @ObservedObject in the label alone does not).
    @ObservedObject private var menuState = MenuState.shared

    var body: some Scene {
        MenuBarExtra {
            PopoverContainer(controller: appDelegate.controller, app: appDelegate)
                .frame(width: 300, height: 322)
        } label: {
            MenuLabel(state: menuState)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = FiddleController()
    private var mainWindowController: MainWindowController?
    // Sparkle auto-updater. Reads SUFeedURL + SUPublicEDKey from Info.plist and,
    // with SUEnableAutomaticChecks, checks the appcast in the background.
    private var updaterController: SPUStandardUpdaterController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.menuState = MenuState.shared
        updaterController = SPUStandardUpdaterController(startingUpdater: true,
                                                         updaterDelegate: nil,
                                                         userDriverDelegate: nil)
        let wc = MainWindowController(controller: controller)
        wc.onCheckForUpdates = { [weak self] in self?.checkForUpdates() }
        mainWindowController = wc
        // Menu-bar-only means exactly that: no main window thrown up at every
        // launch (or login). The menu-bar popover's "Open fiddle" and app
        // reopen still summon it.
        if !controller.store.settings.prefs.menuBarOnly {
            wc.show()
        }
        // Warnings about unverified settings get a native alert, on the next
        // turn of the run loop so launch can finish. The window (if any) comes
        // up once its page has loaded, after the alert is dismissed.
        DispatchQueue.main.async { [controller] in controller.presentStartupNotices() }
    }

    /// Triggered by the About overlay's "Check for Updates" button.
    func checkForUpdates() { updaterController?.checkForUpdates(nil) }

    func showMainWindow() { mainWindowController?.show() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showMainWindow()
        return true
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        controller.recheckPermissions()
        controller.presentStartupNotices()
    }
    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }
}
