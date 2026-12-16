import AppKit
import TouchBarCore

/// The menu bar item: the only window-less way to configure or quit a background app.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private unowned let controller: AppController

    init(controller: AppController) {
        self.controller = controller
        super.init()
        item.button?.image = symbolImage("sparkle")
        item.button?.toolTip = "ClaudeTouchBar"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: controller.menuSummary, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if controller.isBarShown {
            menu.addItem(make("Hide Touch Bar", #selector(hide)))
        } else {
            menu.addItem(make("Show Touch Bar Now", #selector(show)))
        }
        let modes = NSMenuItem(title: "Show", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (title, mode) in [("While Claude Is Working or in Front", BarVisibility.Mode.auto),
                              ("Always", .always),
                              ("Only for Questions", .questionsOnly)] {
            let entry = make(title, #selector(pickMode(_:)))
            entry.representedObject = mode.rawValue
            entry.state = controller.visibilityMode == mode ? .on : .off
            submenu.addItem(entry)
        }
        modes.submenu = submenu
        menu.addItem(modes)
        menu.addItem(.separator())

        menu.addItem(make("Refresh Plan Usage (/touchbar-sync)", #selector(sync)))

        if KeyTyper.isTrusted {
            let entry = NSMenuItem(title: "Typing Commands: Allowed", action: nil, keyEquivalent: "")
            entry.state = .on
            entry.isEnabled = false
            menu.addItem(entry)
        } else {
            menu.addItem(make("Allow Typing Commands…", #selector(allowTyping)))
        }

        if controller.hooksInstalled {
            let entry = NSMenuItem(title: "Claude Code Hooks: Installed", action: nil, keyEquivalent: "")
            entry.state = .on
            entry.isEnabled = false
            menu.addItem(entry)
        } else {
            menu.addItem(make("Install Claude Code Hooks", #selector(installHooks)))
        }

        menu.addItem(.separator())
        menu.addItem(make("Quit ClaudeTouchBar", #selector(quit)))
    }

    private func make(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    @objc private func show() { controller.showNow() }
    @objc private func hide() { controller.hideNow() }
    @objc private func sync() { controller.barTappedSync() }
    @objc private func quit() { controller.quitUntilReopened() }

    @objc private func pickMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = BarVisibility.Mode(rawValue: raw) else { return }
        controller.setVisibilityMode(mode)
    }

    @objc private func allowTyping() {
        KeyTyper.promptForTrust()
        KeyTyper.openAccessibilitySettings()
    }

    /// Runs the bundled helper's own installer, so there is exactly one implementation of it.
    @objc private func installHooks() {
        guard let helper = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("ctb"),
              FileManager.default.isExecutableFile(atPath: helper.path)
        else { return }
        let process = Process()
        process.executableURL = helper
        process.arguments = ["install"]
        try? process.run()
    }
}
