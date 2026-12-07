import AppKit

// Plain SwiftPM executable (no .app bundle): an accessory app has no Dock icon and no main window,
// just the status-bar item. This runs fine as a bare binary under Command Line Tools.
// The daemon may close its end of the status socket while we are still writing a request (it is
// stopping, or restarting during an update): fail that write with EPIPE instead of dying.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let controller = StatusController()
let delegate = AppDelegate(controller: controller)
app.delegate = delegate
app.run()

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller: StatusController

    init(controller: StatusController) {
        self.controller = controller
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }
}
