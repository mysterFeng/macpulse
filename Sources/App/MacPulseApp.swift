import SwiftUI
import AppKit

final class MacPulseAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != getpid() }
            if !others.isEmpty {
                NSApplication.shared.terminate(nil)
                return
            }
        }
        mp_sensors_init()
    }

    func applicationWillTerminate(_ notification: Notification) {
        mp_sensors_close()
    }
}

@main
struct MacPulseApp: App {
    @NSApplicationDelegateAdaptor(MacPulseAppDelegate.self) private var appDelegate
    @StateObject private var store = PulseStore()

    var body: some Scene {
        MenuBarExtra {
            DashboardPopoverView(store: store)
        } label: {
            MenuBarLabelView(state: store.menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}
