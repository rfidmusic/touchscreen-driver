// SPDX-License-Identifier: GPL-2.0-or-later
// Which control a tap snaps to, on made-up layouts. Run: make snaptest
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FAIL: \(msg)") } }

let a = CGRect(x: 100, y: 100, width: 20, height: 20)
func layout(_ controls: [CGRect], other: CGRect = .null) -> (CGPoint) -> TapSnap.Under {
    { p in
        if let i = controls.firstIndex(where: { $0.contains(p) }) { return .control(i) }
        return other.contains(p) ? .other : .background
    }
}
func snap(_ x: Double, _ y: Double, _ under: (CGPoint) -> TapSnap.Under) -> CGPoint {
    TapSnap.target(for: CGPoint(x: x, y: y), under: under).at
}
func moved(_ x: Double, _ y: Double, to r: CGRect?, _ under: (CGPoint) -> TapSnap.Under, _ msg: String) {
    let q = snap(x, y, under)
    check(r.map { $0.contains(q) } ?? (q == CGPoint(x: x, y: y)), "\(msg): (\(x), \(y)) went to \(q)")
}

moved(110, 110, to: nil, layout([a]), "a tap on the control stays")
moved(101, 101, to: nil, layout([a]), "a tap on its corner stays")
for (x, y) in [(94.0, 110.0), (128, 110), (110, 94), (110, 128), (94, 94)] { moved(x, y, to: a, layout([a]), "a near miss snaps") }
moved(85, 110, to: nil, layout([a]), "15 points away stays")
moved(94, 110, to: nil, layout([a], other: CGRect(x: 0, y: 0, width: 99, height: 300)), "a tap in text stays")

// Two controls with a gap: the nearer one, or neither when it is a tie.
let b = CGRect(x: 132, y: 100, width: 20, height: 20)
moved(123, 110, to: a, layout([a, b]), "nearer the left one")
moved(129, 110, to: b, layout([a, b]), "nearer the right one")
moved(126, 110, to: nil, layout([a, b]), "in the middle: no guess")

// A slow app: give up, click where the finger was.
var clock = 0.0
let slow = TapSnap.target(for: CGPoint(x: 94, y: 110), now: { clock }) { p in clock += 0.05; return layout([a])(p) }.at
check(slow == CGPoint(x: 94, y: 110), "a slow app does not hold the tap up")

print(failures == 0 ? "snap tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
