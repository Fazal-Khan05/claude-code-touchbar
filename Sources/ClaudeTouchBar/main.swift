// ClaudeTouchBar — shows what Claude Code is doing on the MacBook Pro Touch Bar.
// A background app with no Dock icon and no windows: a Touch Bar and a menu bar item.
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let controller = AppController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.shutdown()
    }
}

signal(SIGPIPE, SIG_IGN)

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate()
application.delegate = delegate

// Leave the Touch Bar and the socket tidy when asked to stop from outside.
let terminate = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
terminate.setEventHandler { application.terminate(nil) }
terminate.resume()

application.run()
