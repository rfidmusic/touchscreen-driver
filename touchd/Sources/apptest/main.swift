// SPDX-License-Identifier: GPL-2.0-or-later
// touchapptest: shows what macOS itself delivers to an ordinary app (no seize, no touchd).
// Opens a window on the touchscreen's display and draws every NSTouch it receives,
// direct (touchscreen) or indirect (trackpad-style), plus magnify/rotate gestures.
//
//   touchapptest [--display NAME] [--seconds N]    Esc quits

import AppKit

var displayName: String?   // default: the main display
var seconds = 180.0
var argv = Array(CommandLine.arguments.dropFirst())
while !argv.isEmpty {
    let a = argv.removeFirst()
    if a == "--display", !argv.isEmpty { displayName = argv.removeFirst() }
    else if a == "--seconds", !argv.isEmpty { seconds = Double(argv.removeFirst()) ?? seconds }
}
setvbuf(stdout, nil, _IOLBF, 0)

final class TestView: NSView {
    var touches: [ObjectIdentifier: (type: NSTouch.TouchType, p: CGPoint)] = [:]
    var maxDirect = 0, maxIndirect = 0
    var mouseEvents = 0, clicksElsewhere = 0, magnify = 0.0, rotate = 0.0, scrollEvents = 0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        allowedTouchTypes = [.direct, .indirect]
        wantsRestingTouches = true
    }
    required init?(coder: NSCoder) { fatalError() }

    private func take(_ e: NSEvent) {
        touches = [:]
        for t in e.touches(matching: .touching, in: self) {
            let p: CGPoint = t.type == .direct
                ? convert(t.location(in: self), from: nil)
                : CGPoint(x: t.normalizedPosition.x * bounds.width,
                          y: (1 - t.normalizedPosition.y) * bounds.height)
            touches[ObjectIdentifier(t.identity as AnyObject)] = (t.type, p)
        }
        let d = touches.values.filter { $0.type == .direct }.count
        let i = touches.count - d
        if d > maxDirect || i > maxIndirect {
            maxDirect = max(maxDirect, d); maxIndirect = max(maxIndirect, i)
            print("touches now: direct=\(d) indirect=\(i)  (max direct=\(maxDirect) indirect=\(maxIndirect))")
        }
        needsDisplay = true
    }
    override func touchesBegan(with e: NSEvent) { take(e) }
    override func touchesMoved(with e: NSEvent) { take(e) }
    override func touchesEnded(with e: NSEvent) { take(e) }
    override func touchesCancelled(with e: NSEvent) { take(e) }
    override func mouseDown(with e: NSEvent) { mouseEvents += 1; needsDisplay = true }
    override func magnify(with e: NSEvent) { magnify += e.magnification; needsDisplay = true }
    override func rotate(with e: NSEvent) { rotate += Double(e.rotation); needsDisplay = true }
    override func scrollWheel(with e: NSEvent) { scrollEvents += 1; needsDisplay = true }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { finish() } }

    override func draw(_ r: NSRect) {
        NSColor(calibratedWhite: 0.1, alpha: 1).setFill(); bounds.fill()
        let lines = [
            "What macOS delivers to apps (Apple driver, no touchd)",
            "touches now: \(touches.count)   max direct: \(maxDirect)   max indirect (trackpad-style): \(maxIndirect)",
            "clicks: \(mouseEvents)   clicks outside this window: \(clicksElsewhere)   scroll events: \(scrollEvents)   pinch: \(String(format: "%.2f", magnify))   rotate: \(String(format: "%.0f", rotate))°",
            "On the touchscreen: 1. tap 5 times  2. drag one finger  3. drag two fingers  4. pinch  5. hold five fingers",
            "Esc to quit",
        ]
        for (i, s) in lines.enumerated() {
            (s as NSString).draw(at: CGPoint(x: 30, y: 24 + i * 40), withAttributes:
                [.font: NSFont.systemFont(ofSize: i == 0 ? 30 : 24, weight: i == 0 ? .bold : .regular),
                 .foregroundColor: NSColor.white])
        }
        for t in touches.values {
            (t.type == .direct ? NSColor.systemGreen : NSColor.systemOrange).setFill()
            NSBezierPath(ovalIn: CGRect(x: t.p.x - 45, y: t.p.y - 45, width: 90, height: 90)).fill()
        }
    }

    func finish() {
        print("RESULT max direct touches=\(maxDirect) max indirect touches=\(maxIndirect) "
              + "clicks=\(mouseEvents) clicksElsewhere=\(clicksElsewhere) scrollEvents=\(scrollEvents) "
              + String(format: "pinch=%.2f rotate=%.0f", magnify, rotate))
        exit(0)
    }
}

final class Window: NSWindow { override var canBecomeKey: Bool { true } }

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let screen: NSScreen = (displayName.map { n in
    NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains(n) }
} ?? NSScreen.main) ?? {
    print("display not found; use --display NAME"); exit(1)
}()
print("screen touchCapabilities raw value: \((screen.value(forKey: "touchCapabilities") as? Int).map(String.init) ?? "n/a")")
let window = Window(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered,
                    defer: false, screen: screen)
window.setFrame(screen.frame, display: true)
window.level = .floating
let view = TestView(frame: CGRect(origin: .zero, size: screen.frame.size))
window.contentView = view
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(view)
app.activate(ignoringOtherApps: true)
// macOS may turn a touch into a click on another display.
let elsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
    view.clicksElsewhere += 1; view.needsDisplay = true
}
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { view.finish() }
app.run()
