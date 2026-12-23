// SPDX-License-Identifier: GPL-2.0-or-later
// Turns gesture Actions into real macOS input with CGEvent. Needs Accessibility permission.

import CoreGraphics
import Foundation

final class EventOutput {
    private let source = CGEventSource(stateID: .hidSystemState)
    /// Experimental: mark mouse events as touch-generated (NSEvent.EventSubtype.touch = 3),
    /// to test whether macOS 27 switches its UI to touch mode for them.
    var markAsTouch = false
    private var scrollRemainder = Point(x: 0, y: 0)

    func perform(_ action: Action) {
        switch action {
        case .move(let p):
            mouse(.mouseMoved, p, button: .left)
        case .leftDown(let p, let clicks):
            mouse(.leftMouseDown, p, button: .left, clicks: clicks)
        case .leftDrag(let p):
            mouse(.leftMouseDragged, p, button: .left)
        case .leftUp(let p, let clicks):
            mouse(.leftMouseUp, p, button: .left, clicks: clicks)
        case .rightClick(let p):
            mouse(.rightMouseDown, p, button: .right)
            mouse(.rightMouseUp, p, button: .right)
        case .scroll(let dx, let dy, let phase, let at):
            scroll(dx: dx, dy: dy, phase: phase, at: at)
        case .key(let k):
            key(k)
        }
    }

    private func mouse(_ type: CGEventType, _ p: Point, button: CGMouseButton, clicks: Int = 1) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type,
                              mouseCursorPosition: CGPoint(x: p.x, y: p.y), mouseButton: button)
        else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        if markAsTouch { e.setIntegerValueField(.mouseEventSubtype, value: 3) }
        e.post(tap: .cghidEventTap)
    }

    private func scroll(dx: Double, dy: Double, phase: ScrollPhase, at p: Point) {
        if phase == .began { scrollRemainder = Point(x: 0, y: 0) }
        // Content follows the fingers: finger up (negative dy) scrolls content up.
        let fx = dx + scrollRemainder.x, fy = dy + scrollRemainder.y
        let ix = fx.rounded(.towardZero), iy = fy.rounded(.towardZero)
        scrollRemainder = Point(x: fx - ix, y: fy - iy)
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32(iy), wheel2: Int32(ix), wheel3: 0) else { return }
        e.location = CGPoint(x: p.x, y: p.y)
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        // kCGScrollWheelEventScrollPhase (99): 1 began, 2 changed, 4 ended
        let phaseValue: Int64 = phase == .began ? 1 : phase == .changed ? 2 : 4
        e.setIntegerValueField(CGEventField(rawValue: 99)!, value: phaseValue)
        e.post(tap: .cghidEventTap)
    }

    private func key(_ k: Key) {
        // Virtual key codes: 126 up, 125 down, 123 left, 124 right, 24 '=', 27 '-'
        let (code, flags): (CGKeyCode, CGEventFlags) = {
            switch k {
            case .missionControl: return (126, .maskControl)
            case .appExpose: return (125, .maskControl)
            case .spaceLeft: return (123, .maskControl)
            case .spaceRight: return (124, .maskControl)
            case .zoomIn: return (24, .maskCommand)
            case .zoomOut: return (27, .maskCommand)
            }
        }()
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            else { continue }
            e.flags = flags
            e.post(tap: .cghidEventTap)
        }
    }
}

/// "Return Mouse After Touch": macOS has one cursor and clicks land where it is, so every touch
/// moves it to the touchscreen. This remembers where the mouse was when a touch begins and moves
/// it back once all fingers are up and the gesture is over (after the double-tap window), unless
/// the mouse was moved meanwhile. A mouse-moved event (not a silent warp) is used, so apps under
/// the restored position update their hover state.
final class CursorReturn {
    static let key = "returnMouseAfterTouch"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }
    /// Wait after the last finger lifts: longer than the double/triple-tap window.
    var delay = 0.5

    private var saved: CGPoint?
    private var pending: DispatchWorkItem?
    private let output: EventOutput

    init(_ output: EventOutput) { self.output = output }

    private var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// First finger down on a touchscreen whose display has these bounds.
    func began(on display: CGRect) {
        pending?.cancel(); pending = nil
        guard enabled, saved == nil else { return }
        let p = cursor
        if !display.contains(p) { saved = p }   // already on the touchscreen: nothing to return to
    }

    /// All fingers up. `display`: the touchscreen's display bounds.
    func ended(on display: CGRect) {
        guard saved != nil else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let back = self.saved else { return }
            self.saved = nil
            self.pending = nil
            // Moved off the touchscreen by the mouse in the meantime: leave it where it is.
            guard self.enabled, display.contains(self.cursor) else { return }
            self.output.perform(.move(Point(x: back.x, y: back.y)))
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Gesture cancelled (pause, unplug, released to another app): forget without moving.
    func reset() { pending?.cancel(); pending = nil; saved = nil }
}
