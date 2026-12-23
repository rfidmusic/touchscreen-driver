// SPDX-License-Identifier: GPL-2.0-or-later
// Large window buttons on a real window of another process (this program, started again with
// --window). Run: make buttontest. Shows a small window for a few seconds.
import AppKit
import ApplicationServices

if CommandLine.arguments.contains("--window") {
    final class D: NSObject, NSWindowDelegate {
        func windowWillClose(_ n: Notification) { print("closed"); exit(0) }
        func windowDidMiniaturize(_ n: Notification) { print("minimized"); (n.object as? NSWindow)?.deminiaturize(nil) }
    }
    setvbuf(stdout, nil, _IOLBF, 0)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let w = NSWindow(contentRect: CGRect(x: 300, y: 300, width: 420, height: 260),
                     styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let d = D()
    w.title = "Touch'd button test"
    w.delegate = d
    w.isReleasedWhenClosed = false
    w.level = .floating
    w.orderFrontRegardless()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
        let f = w.frame, top = CGDisplayBounds(CGMainDisplayID()).height
        print("frame \(f.minX) \(top - f.maxY) \(f.width) \(f.height)")
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { exit(1) }
    app.run()
}

var failures = 0
func check(_ ok: Bool, _ msg: String) { print(ok ? "PASS" : "FAIL", msg); if !ok { failures += 1 } }
_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)
NSApp.finishLaunching()
func pump(_ t: Double) {
    let end = Date().addingTimeInterval(t)
    while let e = NSApp.nextEvent(matching: .any, until: end, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
}

let wb = WindowButtons()
func panels() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0 is NSPanel } }
func press(_ label: String) {
    let b = panels().first?.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
    b?.performClick(nil)
}
// The panel alone, with stand-ins for the real buttons: needs no permission.
let fake = AXUIElementCreateApplication(getpid())
let targets = WindowButtons.Kind.allCases.enumerated().map { i, k in
    WindowButtons.Target(kind: k, element: fake, frame: CGRect(x: 2 + 20 * i, y: 40, width: 14, height: 16), enabled: k != .minimize)
}
wb.present(targets)
pump(0.3)
let labels = panels().first?.contentView?.subviews.compactMap { ($0 as? NSButton)?.accessibilityLabel() }
check(labels == ["Close window", "Minimize window", "Zoom window"], "the panel has the three buttons")
check(panels().first.map { $0.frame.minX >= 0 } == true, "the panel stays on the display")
check(!panels().contains { $0.isKeyWindow }, "the panel does not take the keyboard")
if let w = panels().first, let v = w.contentView, let out = ProcessInfo.processInfo.environment["BUTTONS_PNG"],
   let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
    v.cacheDisplay(in: v.bounds, to: r)
    try r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
}
wb.touchBegan(at: CGPoint(x: 30, y: 60))
check(panels().count == 1, "touching the panel keeps it")
wb.touchBegan(at: CGPoint(x: 900, y: 700))
check(panels().isEmpty, "touching elsewhere puts it away")
wb.present(targets)
pump(WindowButtons.showTime + 0.5)
check(panels().isEmpty, "it goes away by itself")

// A real window needs Accessibility permission.
guard AXIsProcessTrusted() else {
    print("SKIPPED the real-window part: the terminal has no Accessibility permission")
    exit(failures == 0 ? 0 : 1)
}
let child = Process(), pipe = Pipe()
var text = ""
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["--window"]
child.standardOutput = pipe
pipe.fileHandleForReading.readabilityHandler = { h in
    let s = String(decoding: h.availableData, as: UTF8.self)
    DispatchQueue.main.async { text += s }
}
try child.run()
for _ in 0..<50 where !text.contains("frame ") { pump(0.1) }
let n = text.split(separator: "\n").first { $0.hasPrefix("frame ") }?.split(separator: " ").compactMap { Double($0) } ?? []
guard n.count == 4 else { print("FAIL no test window"); child.terminate(); exit(1) }
let win = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])

let near = WindowButtons.targets(near: CGPoint(x: win.minX + 20, y: win.minY + 14))
check(near.map(\.kind) == [.close, .minimize, .zoom], "finds the three buttons (\(near.map(\.frame)))")
check(!WindowButtons.targets(near: CGPoint(x: win.minX - 3, y: win.minY - 3)).isEmpty, "a tap just outside the corner counts")
check(WindowButtons.targets(near: CGPoint(x: win.midX, y: win.minY + 14)).isEmpty, "the middle of the title bar does not")
check(WindowButtons.targets(near: CGPoint(x: win.minX + 20, y: win.midY)).isEmpty, "window content does not")

let at = CGPoint(x: win.minX + 20, y: win.minY + 14)
check(wb.show(for: at) && panels().count == 1, "a tap shows the large buttons")
pump(0.3)
wb.touchBegan(at: CGPoint(x: win.maxX, y: win.maxY))
check(panels().isEmpty, "touching elsewhere puts them away")
_ = wb.show(for: at)
press("Minimize window")
for _ in 0..<30 where !text.contains("minimized") { pump(0.1) }
check(text.contains("minimized") && panels().isEmpty, "Minimize minimizes the window")
pump(1.5)
check(wb.show(for: at), "shown again after the window is back")
press("Close window")
for _ in 0..<30 where !text.contains("closed") { pump(0.1) }
check(text.contains("closed"), "Close closes the window")
if child.isRunning { child.terminate() }
exit(failures == 0 ? 0 : 1)
