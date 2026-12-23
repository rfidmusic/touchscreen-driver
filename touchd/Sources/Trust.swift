// SPDX-License-Identifier: GPL-2.0-or-later
// Asks whether a touchscreen may control this Mac.
//
// Any USB device can claim to be a touchscreen, so Touch'd acts on one only after the user
// trusts it. The window is not modal (HID callbacks keep running, and unplugging the device
// closes it). Trust needs a real mouse click: an untrusted device's touch and mouse interfaces are
// held, but its keyboard interface is not, and could otherwise focus the button and press Space. The device's name comes from the
// device itself, so its USB IDs are shown too.

import AppKit

final class TrustPrompt: NSObject {
    private let alert = NSAlert()
    private var done: ((Bool) -> Void)?

    init(name: String, key: String, done: @escaping (Bool) -> Void) {
        self.done = done
        super.init()
        alert.alertStyle = .warning
        alert.messageText = "Trust this touchscreen?"
        alert.informativeText = """
            A USB device that calls itself \u{201C}\(name)\u{201D} (ID \(key)) wants to work as a touchscreen.

            A trusted touchscreen can click and type shortcuts anywhere on this Mac. Trust it only if \
            you connected it yourself. Until you choose, its touches are ignored.
            """
        for (title, action) in [("Don't Trust", #selector(deny)), ("Trust", #selector(allow))] {
            let b = alert.addButton(withTitle: title)
            b.target = self
            b.action = action
        }
        // After layout: NSAlert assigns Return and Escape itself.
        alert.layout()
        alert.buttons.forEach { $0.keyEquivalent = "" }

        let w = alert.window
        w.level = .modalPanel
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let f = NSScreen.screens.first?.visibleFrame {   // the display with the menu bar
            w.setFrameOrigin(CGPoint(x: f.midX - w.frame.width / 2, y: f.midY - w.frame.height / 2))
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func allow() {
        guard let e = NSApp.currentEvent, e.type == .leftMouseUp, e.window === alert.window else {
            NSSound.beep()
            return
        }
        answer(true)
    }
    @objc private func deny() { answer(false) }
    private func answer(_ v: Bool) {
        let d = done
        close()
        d?(v)
    }
    func close() {
        done = nil
        alert.window.orderOut(nil)
    }
}
