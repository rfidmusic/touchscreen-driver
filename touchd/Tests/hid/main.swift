// SPDX-License-Identifier: GPL-2.0-or-later
// Tests for the generic HID touch parser (TouchHID.swift).
//   1. ILITEK 222A:0001 descriptor (read from the real panel): layout found; mouse interface rejected.
//   2. Generated ILITEK reports decode the same as the panel's known layout, written out by hand.
//   3. A synthetic hybrid-mode screen (2 fingers per report, 3 contacts) assembles one frame.
//   4. A single-touch screen without finger collections decodes one contact.
//   5. Device Mode feature is found.
// Run: make hidtest

import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) {
    if !ok { failures += 1; print("FAIL: \(msg)") }
}
func hex(_ s: String) -> [UInt8] {
    let c = Array(s.trimmingCharacters(in: .whitespacesAndNewlines))
    return stride(from: 0, to: c.count - 1, by: 2).compactMap { UInt8(String(c[$0...$0 + 1]), radix: 16) }
}
let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/hid")
func load(_ name: String) -> [UInt8] {
    hex((try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? "")
}

// 1. layouts
guard let L = TouchLayout(descriptor: load("ilitek-touch.hex")) else { print("FAIL: no ILITEK layout"); exit(1) }
check(L.usesReportIDs && L.reportID == 4, "report ID 4")
check(L.fingers.count == 10, "10 fingers, got \(L.fingers.count)")
check(L.contactCount != nil && L.scanTime != nil, "count + scan time")
check(L.probeFeatures == [2, 6], "probe features 2, 6, got \(L.probeFeatures)")
check(L.fingers[0].x.logicalMax == 16384, "X max 16384")
check(TouchLayout(descriptor: load("ilitek-mouse.hex")) == nil, "mouse interface is not a touch screen")

// 2. generated reports vs. the known ILITEK layout
func reference(_ b: [UInt8]) -> [Contact] {
    let count = min(Int(b[55]), 10)
    return (0..<count).map { i in
        let o = 1 + 5 * i
        let x = Double(UInt16(b[o + 1]) | UInt16(b[o + 2]) << 8)
        let y = Double(UInt16(b[o + 3]) | UInt16(b[o + 4]) << 8)
        return Contact(id: Int(b[o] & 0x3F), tip: b[o] & 0x40 != 0, x: min(x / 16384, 1), y: min(y / 16384, 1))
    }
}
// Generated reports with a fixed seed, so a failure repeats.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {   // SplitMix64
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
var rng = SeededRandom(state: 1)
let dec = TouchDecoder(L)
let compared = 10_000
var mismatched = 0
for _ in 0..<compared {
    var b = (0..<64).map { _ in UInt8.random(in: 0...255, using: &rng) }
    b[0] = 4
    b[55] = UInt8.random(in: 1...10, using: &rng)
    for i in 0..<10 {   // X and Y within the panel's range, limits included
        for o in [2 + 5 * i, 4 + 5 * i] {
            let v = UInt16.random(in: 0...16384, using: &rng)
            b[o] = UInt8(v & 0xFF); b[o + 1] = UInt8(v >> 8)
        }
    }
    let got = b.withUnsafeBufferPointer { dec.feed($0) }
    let want = reference(b)
    if got?.contacts != want {
        mismatched += 1
        if mismatched <= 3 { print("mismatch: want \(want) got \(String(describing: got?.contacts))") }
    }
}
check(mismatched == 0, "\(mismatched) of \(compared) generated reports decode differently")

// 3. hybrid: report ID 1, 2 finger collections (tip 1 bit + pad 7, id 8, x 16, y 16), count 8
var hy: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x85, 0x01]
for _ in 0..<2 {
    hy += [0x09, 0x22, 0xA1, 0x02,
           0x09, 0x42, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
           0x75, 0x07, 0x81, 0x03,
           0x09, 0x51, 0x25, 0x7F, 0x75, 0x08, 0x81, 0x02,
           0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x26, 0xFF, 0x0F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02,
           0x05, 0x0D, 0xC0]
}
hy += [0x09, 0x54, 0x25, 0x0A, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02,
       0x09, 0x52, 0x25, 0x0A, 0x75, 0x08, 0x95, 0x01, 0x85, 0x03, 0xB1, 0x02, 0xC0]
guard let H = TouchLayout(descriptor: hy) else { print("FAIL: no hybrid layout"); exit(1) }
check(H.fingers.count == 2 && H.contactCount != nil, "hybrid layout")
check(H.deviceMode?.reportID == 3 && H.featureLengths[3] == 1, "device mode feature in report 3")
func slot(_ tip: Bool, _ id: UInt8, _ x: UInt16, _ y: UInt16) -> [UInt8] {
    [tip ? 1 : 0, id, UInt8(x & 0xFF), UInt8(x >> 8), UInt8(y & 0xFF), UInt8(y >> 8)]
}
let hd = TouchDecoder(H)
let r1 = [1] + slot(true, 5, 0, 0) + slot(true, 6, 4095, 4095) + [3]
let r2 = [1] + slot(true, 7, 2048, 1024) + slot(false, 0, 0, 0) + [0]
check(r1.withUnsafeBufferPointer { hd.feed($0) } == nil, "first hybrid report waits for the rest")
let f = r2.withUnsafeBufferPointer { hd.feed($0) }
check(f?.contacts.map(\.id) == [5, 6, 7], "hybrid frame has 3 contacts, got \(String(describing: f?.contacts))")
check(f?.contacts[1].x == 1 && abs((f?.contacts[2].x ?? 0) - 2048.0 / 4095) < 1e-9, "hybrid positions")

// 4. single touch, no report IDs: tip 1 bit, pad 7, x 16, y 16
let st: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01,
                   0x09, 0x42, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
                   0x75, 0x07, 0x81, 0x03,
                   0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x26, 0x10, 0x27, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02, 0xC0]
if let S = TouchLayout(descriptor: st) {
    let sf = ([1, 0x88, 0x13, 0x10, 0x27] as [UInt8]).withUnsafeBufferPointer { TouchDecoder(S).feed($0) }
    check(sf?.contacts == [Contact(id: 0, tip: true, x: 0.5, y: 1)], "single touch, got \(String(describing: sf))")
} else { check(false, "single-touch layout") }

// 5. hostile descriptors and reports (security review): no trap, no hang, bounded state.
let head: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x09, 0x22, 0xA1, 0x02, 0x05, 0x01, 0x09, 0x30]
// Report Size and Report Count 0xFFFFFFFF: size * count overflows Int.
check(TouchLayout(descriptor: head + [0x77, 0xFF, 0xFF, 0xFF, 0xFF, 0x97, 0xFF, 0xFF, 0xFF, 0xFF, 0x81, 0x02]) == nil,
      "overflowing size * count is rejected")
// Offsets that add up past the 65535-byte report limit.
check(TouchLayout(descriptor: head + [0x75, 0x08, 0x97, 0x00, 0x00, 0x01, 0x00, 0x81, 0x02]) == nil,
      "report over 65535 bytes is rejected")
// A large but legal count must not loop per item.
let t0 = Date()
var many = hy
many.insert(contentsOf: [0x06, 0x00, 0xFF, 0x09, 0xC5, 0x75, 0x08, 0x96, 0x00, 0xF0, 0xB1, 0x02, 0x05, 0x0D], at: many.count - 1)
check(TouchLayout(descriptor: many) != nil && Date().timeIntervalSince(t0) < 0.5, "large legal count (61440 items) parses quickly")
// A hybrid frame claiming 200 contacts completes at the 64-contact cap instead of growing forever.
let big = TouchDecoder(H)
var done: TouchFrame?
for k in 0..<40 where done == nil {
    let r = [1] + slot(true, UInt8(k), 1, 1) + slot(true, UInt8(k + 100), 1, 1) + [k == 0 ? 200 : 0]
    done = r.withUnsafeBufferPointer { big.feed($0) }
}
check(done?.contacts.count == TouchLayout.maxContacts, "contact count capped, got \(String(describing: done?.contacts.count))")
// Device strings lose control and format characters.
check(TouchHID.clean("Touch\u{1B}[31m\u{202E}Panel\n") == "Touch[31mPanel", "device strings cleaned")
check(TouchHID.clean(String(repeating: "x", count: 500)).count == 64, "device strings capped")

// 6. trust fingerprint: stable, and any changed part (or shifted boundary) is another device.
func fp(_ v: Int, _ p: Int, _ s: String, _ n: String, _ d: [UInt8]) -> String {
    TouchTrust.fingerprint(vendor: v, product: p, serial: s, name: n, descriptor: Data(d))
}
let known = fp(0x222A, 1, "ab", "c", hy)
check(known == fp(0x222A, 1, "ab", "c", hy) && known.count == 64, "fingerprint is stable")
for (what, other) in [("vendor", fp(0x222B, 1, "ab", "c", hy)), ("product", fp(0x222A, 2, "ab", "c", hy)),
                      ("serial", fp(0x222A, 1, "ax", "c", hy)), ("name", fp(0x222A, 1, "ab", "x", hy)),
                      ("descriptor", fp(0x222A, 1, "ab", "c", st)), ("boundary", fp(0x222A, 1, "a", "bc", hy))] {
    check(other != known, "fingerprint covers \(what)")
}

// 7. pointer interfaces: a mouse collection counts even when it is not the primary one.
check(TouchHID.isPointer(usages: [(0xFF00, 1), (0x01, 0x02)]), "secondary mouse collection is a pointer")
check(!TouchHID.isPointer(usages: [(0x01, 0x06), (0x0C, 0x01)]), "keyboard and media keys are not pointers")

print(failures == 0 ? "hid tests passed (\(compared) generated reports)" : "\(failures) failures")
exit(failures == 0 ? 0 : 1)
