// SPDX-License-Identifier: GPL-2.0-or-later
// gesturedump: listen-only event tap that prints the private fields of real trackpad
// gesture events (pinch, rotate, smart zoom, swipes), so touchd can synthesize the same.
// Needs Input Monitoring for the hosting app.   gesturedump [seconds]

import CoreGraphics
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "") ?? 60

// CGEventType raw values of interest (NSEvent types share these numbers):
// 29 gesture, 30 magnify, 18 rotate, 19 beginGesture, 20 endGesture, 31 swipe, 32 smartMagnify
let interesting: Set<UInt32> = [18, 19, 20, 29, 30, 31, 32, 34]
// All events: some macOS versions only pass gesture events to an all-events tap.
let mask: CGEventMask = ~0

let callback: CGEventTapCallBack = { _, type, event, _ in
    guard interesting.contains(type.rawValue) else { return Unmanaged.passUnretained(event) }
    var parts: [String] = []
    for f in 0...255 {
        guard let field = CGEventField(rawValue: UInt32(f)) else { continue }
        let i = event.getIntegerValueField(field)
        let d = event.getDoubleValueField(field)
        if i != 0 || d != 0 {
            parts.append(d != Double(i) ? "\(f)=\(i)/\(String(format: "%.5g", d))" : "\(f)=\(i)")
        }
    }
    print("type=\(type.rawValue) " + parts.joined(separator: " "))
    return Unmanaged.passUnretained(event)
}

guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                  options: .listenOnly, eventsOfInterest: mask,
                                  callback: callback, userInfo: nil) else {
    print("cannot create event tap (Input Monitoring not granted?)"); exit(1)
}
let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
CGEvent.tapEnable(tap: tap, enable: true)
print("recording gesture events for \(Int(seconds)) s: pinch, then rotate, on the trackpad")
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
CFRunLoopRun()
