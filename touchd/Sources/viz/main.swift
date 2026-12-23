// SPDX-License-Identifier: GPL-2.0-or-later
// touchviz: multitouch visualizer. Fills the touchscreen's display with a window and draws
// one circle per contact, labelled with its contact ID, plus the live contact count.
// Works with any HID touch screen (TouchHID.swift). Seizes its touch interface while running so macOS does not also move the cursor.
//
//   touchviz [--display NAME] [--seconds N]     quit with Esc or after N seconds (default 120)

import AppKit
import IOKit.hid

var displayName: String?   // default: the display saved in Touch'd
var seconds = 120.0
var argv = Array(CommandLine.arguments.dropFirst())
while !argv.isEmpty {
    let a = argv.removeFirst()
    if a == "--display", !argv.isEmpty { displayName = argv.removeFirst() }
    else if a == "--seconds", !argv.isEmpty { seconds = Double(argv.removeFirst()) ?? seconds }
}
setvbuf(stdout, nil, _IOLBF, 0)

final class TouchView: NSView {
    var contacts: [Contact] = []
    var maxSeen = 0
    var trails: [Int: [CGPoint]] = [:]
    override var isFlipped: Bool { true }

    static let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen,
        .systemTeal, .systemBlue, .systemIndigo, .systemPurple, .systemPink, .systemBrown]

    func update(_ c: [Contact]) {
        contacts = c.filter { $0.tip }
        maxSeen = max(maxSeen, contacts.count)
        let live = Set(contacts.map(\.id))
        trails = trails.filter { live.contains($0.key) }
        for t in contacts {
            trails[t.id, default: []].append(point(t))
            if trails[t.id]!.count > 60 { trails[t.id]!.removeFirst() }
        }
        needsDisplay = true
    }

    func point(_ c: Contact) -> CGPoint {
        CGPoint(x: c.x * bounds.width, y: c.y * bounds.height)
    }

    override func draw(_ dirty: NSRect) {
        NSColor.black.setFill()
        bounds.fill()
        let big: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 48),
                                                   .foregroundColor: NSColor.white]
        ("Contacts: \(contacts.count)    max seen: \(maxSeen)" as NSString)
            .draw(at: CGPoint(x: 30, y: 24), withAttributes: big)
        ("Esc to quit" as NSString).draw(at: CGPoint(x: 30, y: 84), withAttributes:
            [.font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.gray])

        for c in contacts {
            let color = TouchView.colors[c.id % TouchView.colors.count]
            if let trail = trails[c.id], trail.count > 1 {
                let path = NSBezierPath()
                path.move(to: trail[0])
                trail.dropFirst().forEach { path.line(to: $0) }
                path.lineWidth = 4
                color.withAlphaComponent(0.5).setStroke()
                path.stroke()
            }
            let p = point(c)
            let r: CGFloat = 55
            color.setFill()
            NSBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
            let label = "\(c.id)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 40),
                                                        .foregroundColor: NSColor.black]
            let s = label.size(withAttributes: attrs)
            label.draw(at: CGPoint(x: p.x - s.width / 2, y: p.y - s.height / 2), withAttributes: attrs)
        }
    }
}

final class Window: NSWindow {
    override var canBecomeKey: Bool { true }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { quit() } }
}

var devices: [IOHIDDevice] = []
func quit() {
    for d in devices { IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone)) }
    print("touchviz stopped, max contacts seen: \(view.maxSeen)")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let screen: NSScreen = (displayName.map { n in
    NSScreen.screens.first { $0.localizedName.localizedCaseInsensitiveContains(n) }
} ?? DisplayMap.anyDisplay().flatMap { d in NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d } }) ?? {
    print("display not found; use --display NAME"); exit(1)
}()
let window = Window(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered,
                    defer: false, screen: screen)
window.setFrame(screen.frame, display: true)
window.level = .floating
let view = TouchView(frame: CGRect(origin: .zero, size: screen.frame.size))
window.contentView = view
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)

let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
var decoder: TouchDecoder?
let reportCallback: IOHIDReportCallback = { _, _, _, _, _, report, length in
    guard let f = decoder?.feed(UnsafeBufferPointer(start: report, count: length)) else { return }
    view.update(f.contacts)
}
let matchCallback: IOHIDDeviceCallback = { _, _, _, dev in
    guard decoder == nil, let layout = TouchHID.layout(dev) else { return }   // first touchscreen only
    let r = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
    print(String(format: "%@: seize 0x%08x", TouchHID.name(dev), r))
    guard r == kIOReturnSuccess else { return }
    devices.append(dev)
    decoder = TouchDecoder(layout)
    TouchHID.requestMultitouch(dev, layout, log: true)
    IOHIDDeviceRegisterInputReportCallback(dev, reportBuffer, 4096, reportCallback, nil)
    print("touchviz running on \(screen.localizedName)")
}
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, [kIOHIDDeviceUsagePageKey: 0x0D, kIOHIDDeviceUsageKey: 0x04] as CFDictionary)
IOHIDManagerRegisterDeviceMatchingCallback(manager, matchCallback, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { quit() }
signal(SIGINT, SIG_IGN)
let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sig.setEventHandler { quit() }
sig.resume()

app.run()
