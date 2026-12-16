import AppKit

/// Showing a Touch Bar from an app that is not frontmost.
///
/// The public API only gives the Touch Bar to the frontmost app. Staying visible while the user
/// works in Claude (or anywhere else) needs the same private AppKit/DFRFoundation calls that
/// tools such as MTMR and Pock use. Everything here is looked up at run time and degrades to a
/// no-op if Apple removes it, so the app keeps running (just without a bar).
enum SystemTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)

    private static func classMethod(_ name: String, on cls: AnyClass) -> (IMP, Selector)? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getClassMethod(cls, selector) else { return nil }
        return (method_getImplementation(method), selector)
    }

    static var isAvailable: Bool {
        classMethod("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:", on: NSTouchBar.self) != nil
    }

    /// Puts `bar` in the app region of the Touch Bar, leaving the system Control Strip alone.
    @discardableResult
    static func present(_ bar: NSTouchBar, trayIdentifier: String) -> Bool {
        guard let (imp, selector) = classMethod("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:", on: NSTouchBar.self)
        else { return false }
        typealias Function = @convention(c) (AnyObject, Selector, NSTouchBar, Int64, NSString?) -> Void
        unsafeBitCast(imp, to: Function.self)(NSTouchBar.self, selector, bar, 0, trayIdentifier as NSString)
        return true
    }

    static func dismiss(_ bar: NSTouchBar) {
        guard let (imp, selector) = classMethod("dismissSystemModalTouchBar:", on: NSTouchBar.self) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, NSTouchBar) -> Void
        unsafeBitCast(imp, to: Function.self)(NSTouchBar.self, selector, bar)
    }

    /// Adds an item to the Control Strip (the system buttons on the right).
    static func addTrayItem(_ item: NSTouchBarItem) {
        guard let (imp, selector) = classMethod("addSystemTrayItem:", on: NSTouchBarItem.self) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(imp, to: Function.self)(NSTouchBarItem.self, selector, item)
    }

    static func removeTrayItem(_ item: NSTouchBarItem) {
        guard let (imp, selector) = classMethod("removeSystemTrayItem:", on: NSTouchBarItem.self) else { return }
        typealias Function = @convention(c) (AnyObject, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(imp, to: Function.self)(NSTouchBarItem.self, selector, item)
    }

    static func setControlStripPresence(_ identifier: String, _ present: Bool) {
        guard let dfr, let symbol = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias Function = @convention(c) (NSString, Bool) -> Void
        unsafeBitCast(symbol, to: Function.self)(identifier as NSString, present)
    }
}
