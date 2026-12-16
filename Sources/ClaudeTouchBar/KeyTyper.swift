import AppKit
import ApplicationServices
import TouchBarCore

/// Types a slash command into the frontmost app, as if on the keyboard.
/// macOS only allows this for apps the user has enabled under Privacy & Security → Accessibility.
enum KeyTyper {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system dialog that points the user at the Accessibility list.
    static func promptForTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let queue = DispatchQueue(label: "ctb.typing")
    private static let returnKey: CGKeyCode = 36

    static func type(_ plan: KeystrokePlan) {
        queue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            for character in plan.text {
                post(Array(String(character).utf16), source: source)
                usleep(6_000)
            }
            guard plan.submit else { return }
            // Give the app's command menu a moment to settle on the typed name.
            usleep(280_000)
            press(returnKey, source: source)
        }
    }

    private static func post(_ units: [UniChar], source: CGEventSource?) {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { continue }
            event.flags = []
            event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event.post(tap: .cghidEventTap)
        }
    }

    private static func press(_ key: CGKeyCode, source: CGEventSource?) {
        for keyDown in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown) else { continue }
            event.flags = []
            event.post(tap: .cghidEventTap)
        }
    }
}
