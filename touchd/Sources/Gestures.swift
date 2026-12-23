// SPDX-License-Identifier: GPL-2.0-or-later
// Windows-style touch gesture engine. Pure logic: takes touch frames in screen points,
// emits abstract Actions. No IOKit/CoreGraphics event calls here, so it can be replayed
// from captures in tests.
//
// Gestures (decided per "session" = first finger down until all fingers up):
//   1 finger : tap = left click (double/triple tap = multi-click), drag = left drag,
//              press-and-hold then release = right click
//   2 fingers: pan = scroll (content follows fingers), pinch = zoom (Cmd+= / Cmd+-),
//              quick tap = right click
//   3+ fingers: swipe up = Mission Control, down = App Exposé,
//              left/right = switch Space

import Foundation

struct Point: Equatable {
    var x: Double
    var y: Double
    static func - (a: Point, b: Point) -> Point { Point(x: a.x - b.x, y: a.y - b.y) }
    var length: Double { (x * x + y * y).squareRoot() }
}

enum ScrollPhase { case began, changed, ended }

enum Key { case missionControl, appExpose, spaceLeft, spaceRight, zoomIn, zoomOut }

enum Action: Equatable {
    case move(Point)
    case leftDown(Point, clicks: Int)
    case leftDrag(Point)
    case leftUp(Point, clicks: Int)
    case rightClick(Point)
    case scroll(dx: Double, dy: Double, phase: ScrollPhase, at: Point)
    case key(Key)
}

struct GestureConfig {
    var slop = 12.0              // points a finger may wander and still count as a tap/hold
    var holdTime = 0.6           // s, press-and-hold for right click
    var multiTapTime = 0.4       // s between taps for double/triple click
    var multiTapDistance = 30.0  // points between taps for double/triple click
    var twoFingerTapTime = 0.3   // s, max duration for a two-finger tap
    var pinchThreshold = 40.0    // points of distance change before a 2-finger gesture is a pinch
    var panThreshold = 10.0      // points of centroid motion before a 2-finger gesture is a pan
    var pinchStep = 1.15         // scale ratio per zoom keystroke
    var swipeThreshold = 80.0    // points for a 3+ finger swipe
}

final class GestureEngine {
    private enum TwoMode { case undecided, pan, pinch }

    let config: GestureConfig
    let emit: (Action) -> Void
    /// Asked before a one-finger tap becomes a click; true means the tap was used for something else.
    var interceptTap: (Point) -> Bool = { _ in false }
    /// Where a one-finger tap at this point should click.
    var adjustTap: (Point) -> Point = { $0 }

    // Session state
    private var active = false
    private var maxFingers = 0
    private var sessionStart = 0.0
    private var start = Point(x: 0, y: 0)      // first finger position / gesture origin
    private var last = Point(x: 0, y: 0)
    private var dragging = false
    private var holdArmed = false
    private var twoMode = TwoMode.undecided
    private var pinchRef = 0.0
    private var lastCentroid = Point(x: 0, y: 0)
    private var swipeFired = false
    private var oneFingerCancelled = false

    // Multi-tap tracking across sessions
    private var lastTapTime = -10.0
    private var lastTapPoint = Point(x: 0, y: 0)
    private var tapCount = 0

    init(config: GestureConfig = GestureConfig(), emit: @escaping (Action) -> Void) {
        self.config = config
        self.emit = emit
    }

    /// Feed the fingers currently touching (tip down), in screen points, at time `t` seconds.
    func update(_ fingers: [Point], at t: Double) {
        if fingers.isEmpty {
            if active { endSession(at: t) }
            return
        }
        if !active { beginSession(fingers, at: t) }

        if fingers.count > maxFingers {
            let previous = maxFingers
            maxFingers = fingers.count
            if previous == 1 { cancelOneFinger() }
            if maxFingers == 2 { beginTwo(fingers) }
            if maxFingers >= 3 { start = centroid(fingers); swipeFired = false }
        }

        switch maxFingers {
        case 1: oneFinger(fingers[0], at: t)
        case 2: if fingers.count == 2 { twoFingers(fingers) }
        default: if fingers.count >= 3 { multiFinger(fingers) }
        }
    }

    /// Abort the current gesture without firing taps or clicks: release a held left button
    /// and end a scroll. Use on shutdown, device removal, or when the display disappears.
    func cancel() {
        guard active else { return }
        if maxFingers == 1 && dragging && !oneFingerCancelled { emit(.leftUp(last, clicks: 1)) }
        if maxFingers == 2 && twoMode == .pan {
            emit(.scroll(dx: 0, dy: 0, phase: .ended, at: lastCentroid))
        }
        active = false
        dragging = false
        holdArmed = false
    }

    // MARK: session

    private func beginSession(_ fingers: [Point], at t: Double) {
        active = true
        maxFingers = 0
        sessionStart = t
        start = fingers[0]
        last = fingers[0]
        dragging = false
        holdArmed = false
        oneFingerCancelled = false
        twoMode = .undecided
        emit(.move(start))   // put the cursor under the first finger
    }

    private func endSession(at t: Double) {
        defer { active = false }
        switch maxFingers {
        case 1:
            guard !oneFingerCancelled else { return }
            if dragging {
                emit(.leftUp(last, clicks: 1))
            } else if holdArmed {
                emit(.rightClick(start))
            } else {
                // tap
                if interceptTap(start) { lastTapTime = -10; return }
                if t - lastTapTime < config.multiTapTime,
                   (start - lastTapPoint).length < config.multiTapDistance {
                    tapCount = min(tapCount + 1, 3)
                } else {
                    tapCount = 1
                }
                lastTapTime = t
                lastTapPoint = start
                let at = adjustTap(start)
                if at != start { emit(.move(at)) }
                emit(.leftDown(at, clicks: tapCount))
                emit(.leftUp(at, clicks: tapCount))
            }
        case 2:
            switch twoMode {
            case .pan: emit(.scroll(dx: 0, dy: 0, phase: .ended, at: lastCentroid))
            case .undecided where t - sessionStart < config.twoFingerTapTime:
                emit(.rightClick(lastCentroid))
            default: break
            }
        default: break
        }
    }

    // MARK: one finger

    private func oneFinger(_ p: Point, at t: Double) {
        guard !oneFingerCancelled else { return }
        if !dragging && (p - start).length > config.slop {
            dragging = true
            holdArmed = false
            emit(.leftDown(start, clicks: 1))
        }
        if dragging {
            if p != last { emit(.leftDrag(p)) }
        } else if !holdArmed && t - sessionStart >= config.holdTime {
            holdArmed = true
        }
        last = p
    }

    private func cancelOneFinger() {
        if dragging { emit(.leftUp(last, clicks: 1)) }
        dragging = false
        holdArmed = false
        oneFingerCancelled = true
    }

    // MARK: two fingers

    private func beginTwo(_ f: [Point]) {
        twoMode = .undecided
        pinchRef = (f[0] - f[1]).length
        lastCentroid = centroid(f)
        start = lastCentroid
        emit(.move(lastCentroid))   // scroll targets the view under the fingers
    }

    private func twoFingers(_ f: [Point]) {
        let c = centroid(f)
        let d = (f[0] - f[1]).length
        if twoMode == .undecided {
            if abs(d - pinchRef) > config.pinchThreshold {
                twoMode = .pinch
                pinchRef = d
            } else if (c - start).length > config.panThreshold {
                twoMode = .pan
                emit(.scroll(dx: 0, dy: 0, phase: .began, at: c))
            }
        }
        switch twoMode {
        case .pan:
            let delta = c - lastCentroid
            if delta.x != 0 || delta.y != 0 {
                emit(.scroll(dx: delta.x, dy: delta.y, phase: .changed, at: c))
            }
        case .pinch:
            if pinchRef > 0 {
                if d / pinchRef >= config.pinchStep { emit(.key(.zoomIn)); pinchRef = d }
                else if pinchRef / d >= config.pinchStep { emit(.key(.zoomOut)); pinchRef = d }
            }
        case .undecided: break
        }
        lastCentroid = c
    }

    // MARK: three or more fingers

    private func multiFinger(_ f: [Point]) {
        guard !swipeFired else { return }
        let v = centroid(f) - start
        guard v.length > config.swipeThreshold else { return }
        swipeFired = true
        if abs(v.y) >= abs(v.x) {
            emit(.key(v.y < 0 ? .missionControl : .appExpose))
        } else {
            // Swipe left reveals the Space to the right, like the trackpad.
            emit(.key(v.x < 0 ? .spaceRight : .spaceLeft))
        }
    }

    private func centroid(_ f: [Point]) -> Point {
        let n = Double(f.count)
        return Point(x: f.reduce(0) { $0 + $1.x } / n, y: f.reduce(0) { $0 + $1.y } / n)
    }
}
