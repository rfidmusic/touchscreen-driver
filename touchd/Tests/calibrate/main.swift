// SPDX-License-Identifier: GPL-2.0-or-later
// Touch calibration arithmetic. Run: make caltest
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String) { if !ok { failures += 1; print("FAIL: \(msg)") } }

let b = CGRect(x: 948, y: 2160, width: 1920, height: 1080)
let s = CGPoint(x: 6.0 / 1920, y: -9.0 / 1080)
let mid = TouchShift.correct(CGPoint(x: 1900, y: 2700), by: s, on: b)
check(abs(mid.x - 1894) < 1e-9 && abs(mid.y - 2709) < 1e-9, "the miss is taken off: \(mid)")
check(TouchShift.correct(CGPoint(x: 1900, y: 2700), by: .zero, on: b) == CGPoint(x: 1900, y: 2700), "no miss, no change")
for c in [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.maxY)] {
    check(TouchShift.correct(c, by: s, on: b) == c, "corners stay reachable")
}
// Moving a finger never makes the corrected point go backward or leave the display.
var last = -Double.infinity
for x in stride(from: b.minX, through: b.maxX, by: 0.5) {
    let q = TouchShift.correct(CGPoint(x: x, y: 2700), by: s, on: b).x
    check(q > last && b.minX...b.maxX ~= q, "in order at \(x)")
    last = q
}

let even = (0..<12).map { CGPoint(x: 6 + Double($0 % 3) - 1, y: 9 - Double($0 % 3) + 1) }
check(TouchShift.typical(even) == CGPoint(x: 6, y: 9), "typical miss: \(String(describing: TouchShift.typical(even)))")
check(TouchShift.typical(even.dropLast(2) + [CGPoint(x: 100, y: -60), CGPoint(x: -90, y: 80)]).map { hypot($0.x - 6, $0.y - 9) < 1.5 } == true, "two bad taps hardly matter")
check(TouchShift.typical((0..<12).map { CGPoint(x: Double($0 % 2) * 120 - 60, y: Double($0 % 3) * 60 - 60) }) == nil, "uneven taps are refused")
check(TouchShift.typical(Array(repeating: CGPoint(x: 80, y: 0), count: 12)) == nil, "a very large miss is refused")
check(TouchShift.typical(Array(even.prefix(5))) == nil, "too few taps are refused")
print(failures == 0 ? "calibration tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
