// SPDX-License-Identifier: GPL-2.0-or-later
// The trust prompt: Trust must need a real mouse click on its button. Anything else that presses
// the button (keyboard focus + Space, scripted press) must not answer it. Don't Trust may be
// pressed any way. Shows the prompt for a moment.
import AppKit

var failures = 0
func check(_ ok: Bool, _ msg: String) { print(ok ? "PASS" : "FAIL", msg); if !ok { failures += 1 } }
func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
func pump(_ t: Double) {   // as NSApp.run does, so NSApp.currentEvent is set
    let end = Date().addingTimeInterval(t)
    while let e = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
}

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
NSApp.finishLaunching()

func run(_ title: String, press: (NSButton) -> Void) -> Bool? {
    var answer: Bool?
    let p = TrustPrompt(name: "Test device", key: "0000:0000") { answer = $0 }
    pump(0.3)
    let b = NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(buttons).first { $0.title == title }!
    press(b)
    pump(0.5)
    p.close()
    return answer
}
func click(_ b: NSButton) {
    let at = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil)
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: b.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
    }
}
check(run("Trust") { $0.performClick(nil) } == nil, "Trust pressed without the mouse is ignored")
check(run("Trust", press: click) == true, "Trust clicked with the mouse answers yes")
check(run("Don't Trust") { $0.performClick(nil) } == false, "Don't Trust can be pressed any way")
exit(failures == 0 ? 0 : 1)
