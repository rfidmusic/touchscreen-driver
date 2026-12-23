// SPDX-License-Identifier: GPL-2.0-or-later
// Gesture engine tests. Build/run: make test

var failures = 0
func check(_ name: String, _ cond: Bool, _ detail: @autoclosure () -> String = "") {
    print((cond ? "PASS " : "FAIL ") + name + (cond ? "" : "  " + detail()))
    if !cond { failures += 1 }
}

func run(_ frames: [(Double, [Point])]) -> [Action] {
    var out: [Action] = []
    let e = GestureEngine { out.append($0) }
    for (t, f) in frames { e.update(f, at: t) }
    return out
}

let p = Point(x: 500, y: 300)

// Tap -> move, left down/up with 1 click
do {
    let a = run([(0, [p]), (0.05, [p]), (0.1, [])])
    check("tap", a == [.move(p), .leftDown(p, clicks: 1), .leftUp(p, clicks: 1)], "\(a)")
}

// Double tap -> second click has clickState 2
do {
    let a = run([(0, [p]), (0.05, []), (0.2, [p]), (0.25, [])])
    check("double tap", a.contains(.leftDown(p, clicks: 2)) && a.contains(.leftUp(p, clicks: 2)), "\(a)")
}

// A tap taken by something else posts no click, and the next tap is a first click again
do {
    var out: [Action] = [], taken = 0
    let e = GestureEngine { out.append($0) }
    e.interceptTap = { at in if taken == 0 && at == p { taken += 1; return true }; return false }
    for (t, f) in [(0, [p]), (0.05, []), (0.2, [p]), (0.25, [])] as [(Double, [Point])] { e.update(f, at: t) }
    check("intercepted tap", out == [.move(p), .move(p), .leftDown(p, clicks: 1), .leftUp(p, clicks: 1)], "\(out)")
}

// An adjusted tap clicks at the new place; holds and drags keep theirs
do {
    let q = Point(x: 507, y: 300)
    func run(_ frames: [(Double, [Point])]) -> [Action] {
        var out: [Action] = []
        let e = GestureEngine { out.append($0) }
        e.adjustTap = { _ in q }
        for (t, f) in frames { e.update(f, at: t) }
        return out
    }
    check("adjusted tap", run([(0, [p]), (0.05, [])]) == [.move(p), .move(q), .leftDown(q, clicks: 1), .leftUp(q, clicks: 1)])
    check("hold not adjusted", run([(0, [p]), (0.7, [p]), (0.8, [])]).last == .rightClick(p))
    check("drag not adjusted", run([(0, [p]), (0.05, [Point(x: 560, y: 300)]), (0.1, [])]).contains(.leftDown(p, clicks: 1)))
}

// A drag is never intercepted
do {
    var out: [Action] = []
    let e = GestureEngine { out.append($0) }
    e.interceptTap = { _ in true }
    for (t, f) in [(0, [p]), (0.05, [Point(x: 560, y: 300)]), (0.1, [])] as [(Double, [Point])] { e.update(f, at: t) }
    check("drag not intercepted", out.contains(.leftDown(p, clicks: 1)), "\(out)")
}

// Slow second tap -> two single clicks
do {
    let a = run([(0, [p]), (0.05, []), (1.0, [p]), (1.05, [])])
    check("slow taps stay single", !a.contains(.leftDown(p, clicks: 2)), "\(a)")
}

// Drag -> left down at start, drags, left up at end
do {
    let q = Point(x: 600, y: 300)
    let a = run([(0, [p]), (0.05, [Point(x: 520, y: 300)]), (0.1, [q]), (0.15, [])])
    check("drag", a.first == .move(p) && a.contains(.leftDown(p, clicks: 1))
          && a.contains(.leftDrag(q)) && a.last == .leftUp(q, clicks: 1), "\(a)")
}

// Small jitter under slop stays a tap
do {
    let a = run([(0, [p]), (0.05, [Point(x: 505, y: 303)]), (0.1, [])])
    check("jitter is tap", !a.contains { if case .leftDrag = $0 { return true }; return false }
          && a.contains(.leftDown(p, clicks: 1)), "\(a)")
}

// Press and hold -> right click on release
do {
    let a = run([(0, [p]), (0.3, [p]), (0.7, [p]), (0.8, [])])
    check("hold = right click", a == [.move(p), .rightClick(p)], "\(a)")
}

// Two-finger pan up -> scroll began/changed with negative dy, ended
do {
    let a = run([(0, [Point(x: 400, y: 400), Point(x: 500, y: 400)]),
                 (0.05, [Point(x: 400, y: 370), Point(x: 500, y: 370)]),
                 (0.10, [Point(x: 400, y: 340), Point(x: 500, y: 340)]),
                 (0.15, [])])
    let dys = a.compactMap { if case .scroll(_, let dy, .changed, _) = $0 { return dy }; return nil }
    let began = a.contains { if case .scroll(_, _, .began, _) = $0 { return true }; return false }
    let ended = a.contains { if case .scroll(_, _, .ended, _) = $0 { return true }; return false }
    check("two-finger pan", began && ended && !dys.isEmpty && dys.allSatisfy { $0 < 0 }, "\(a)")
    check("pan sends no clicks", !a.contains { if case .leftDown = $0 { return true }; return false }, "\(a)")
}

// Second finger lands a frame later: still a pan, the 1-finger phase sends no click
do {
    let a = run([(0, [Point(x: 400, y: 400)]),
                 (0.02, [Point(x: 400, y: 400), Point(x: 500, y: 400)]),
                 (0.07, [Point(x: 400, y: 360), Point(x: 500, y: 360)]),
                 (0.12, [])])
    check("staggered 2-finger has no click",
          !a.contains { if case .leftDown = $0 { return true }; return false }, "\(a)")
}

// Two-finger tap -> right click
do {
    let f = [Point(x: 400, y: 400), Point(x: 500, y: 400)]
    let a = run([(0, f), (0.1, f), (0.15, [])])
    check("two-finger tap = right click", a.last == .rightClick(Point(x: 450, y: 400)), "\(a)")
}

// Pinch out -> zoom in
do {
    let a = run([(0, [Point(x: 400, y: 400), Point(x: 500, y: 400)]),
                 (0.05, [Point(x: 370, y: 400), Point(x: 530, y: 400)]),
                 (0.10, [Point(x: 340, y: 400), Point(x: 560, y: 400)]),
                 (0.15, [])])
    check("pinch out = zoom in", a.contains(.key(.zoomIn)) && !a.contains(.key(.zoomOut)), "\(a)")
}

// Pinch in -> zoom out
do {
    let a = run([(0, [Point(x: 300, y: 400), Point(x: 600, y: 400)]),
                 (0.05, [Point(x: 350, y: 400), Point(x: 550, y: 400)]),
                 (0.10, [Point(x: 400, y: 400), Point(x: 500, y: 400)]),
                 (0.15, [])])
    check("pinch in = zoom out", a.contains(.key(.zoomOut)), "\(a)")
}

// Three-finger swipe up -> Mission Control, fired once
do {
    func three(_ dy: Double) -> [Point] {
        [Point(x: 400, y: 500 + dy), Point(x: 500, y: 500 + dy), Point(x: 600, y: 500 + dy)]
    }
    let a = run([(0, three(0)), (0.05, three(-50)), (0.1, three(-100)), (0.15, three(-150)), (0.2, [])])
    let keys = a.filter { if case .key = $0 { return true }; return false }
    check("3-finger swipe up = Mission Control once", keys == [.key(.missionControl)], "\(a)")
}

// Three-finger swipe left -> Space to the right
do {
    func three(_ dx: Double) -> [Point] {
        [Point(x: 400 + dx, y: 500), Point(x: 500 + dx, y: 500), Point(x: 600 + dx, y: 500)]
    }
    let a = run([(0, three(0)), (0.05, three(-60)), (0.1, three(-120)), (0.15, [])])
    check("3-finger swipe left = space right", a.contains(.key(.spaceRight)), "\(a)")
}

// cancel() mid-drag releases the button; cancel() on a resting finger sends no click
do {
    var out: [Action] = []
    let e = GestureEngine { out.append($0) }
    let q = Point(x: 600, y: 300)
    e.update([p], at: 0); e.update([q], at: 0.05); e.cancel()
    check("cancel mid-drag releases button", out.last == .leftUp(q, clicks: 1), "\(out)")
    out = []
    e.update([p], at: 1); e.cancel(); e.update([], at: 1.1)
    check("cancel on resting finger: no click",
          !out.contains { if case .leftDown = $0 { return true }; return false }, "\(out)")
}

// cancel() mid-pan ends the scroll
do {
    var out: [Action] = []
    let e = GestureEngine { out.append($0) }
    e.update([Point(x: 400, y: 400), Point(x: 500, y: 400)], at: 0)
    e.update([Point(x: 400, y: 360), Point(x: 500, y: 360)], at: 0.05)
    e.cancel()
    check("cancel mid-pan ends scroll",
          { if case .scroll(_, _, .ended, _) = out.last! { return true }; return false }(), "\(out)")
}

print(failures == 0 ? "\nall passed" : "\n\(failures) FAILED")
if failures > 0 { fatalError("tests failed") }
