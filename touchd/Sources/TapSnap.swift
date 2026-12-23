// SPDX-License-Identifier: GPL-2.0-or-later
// Snap taps to controls: a fingertip lands a few points off, and many Mac controls are smaller than
// that. When a tap lands on empty background, look for the nearest button, link or similar within
// `reach` and click there instead. A tap that lands on a control, in text or on anything else that
// may use the exact position is never moved. Only taps: drags, holds and scrolls do not come here.
//
// What is under a point comes from the accessibility API (needs the permission). Apps that do not
// describe their controls there get ordinary taps.

import AppKit
import ApplicationServices

/// One attribute of an accessibility element, nil if it has none or the app does not answer.
func axValue(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}

final class TapSnap {
    static let key = "snapTaps"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key) }
    }

    /// What is under a point.
    enum Under: Equatable {
        case control(Int)   // a control that can be snapped to; the number tells controls apart
        case background     // nothing there reacts to a click
        case other          // anything else: leave the tap alone
    }

    /// Why a tap was or was not moved, for the log.
    enum Outcome { case snapped, notBackground, tie, nothingNear, tooSlow }

    static let rings = [3.5, 7.0, 10.5]
    /// Give up after this long, so a slow app does not make taps feel slow.
    static let budget = 0.06

    /// Where to click for a tap at `p`: `p` itself, or the nearest point that is on a control.
    /// Two controls equally near: no guess, a missed tap is better than a wrong click.
    static func target(for p: CGPoint, now: () -> Double = { ProcessInfo.processInfo.systemUptime },
                       under: (CGPoint) -> Under) -> (at: CGPoint, outcome: Outcome) {
        let start = now()
        guard under(p) == .background else { return (p, .notBackground) }
        for r in rings {
            var hits: [Int: [CGPoint]] = [:]
            for i in 0..<8 {
                guard now() - start < budget else { return (p, .tooSlow) }
                let a = Double(i) * .pi / 4, q = CGPoint(x: p.x + r * cos(a), y: p.y + r * sin(a))
                if case .control(let id) = under(q) { hits[id, default: []].append(q) }
            }
            guard let most = hits.values.map(\.count).max() else { continue }
            let best = hits.values.filter { $0.count == most }
            guard best.count == 1 else { return (p, .tie) }
            // The middle one of the points on it: furthest from its corners.
            return (best[0][best[0].count / 2], .snapped)
        }
        return (p, .nothingNear)
    }

    func adjust(_ p: CGPoint) -> CGPoint {
        guard enabled else { return p }
        let t = ProcessInfo.processInfo.systemUptime
        var seen: [(element: AXUIElement, under: Under)] = []
        var looks = 0
        let r = Self.target(for: p) { looks += 1; return Self.look($0, &seen) }
        print(String(format: "tap snap: \(r.outcome), %d looks, %.0f ms", looks, (ProcessInfo.processInfo.systemUptime - t) * 1000))
        return r.at
    }

    // MARK: accessibility

    private static let controls: Set<String> = [
        "AXButton", "AXLink", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXMenuBarItem", "AXDockItem",
    ]
    /// Containers that end the search upward: nothing above them makes a point clickable.
    private static let containers: Set<String> = [
        "AXWindow", "AXSheet", "AXToolbar", "AXScrollArea", "AXWebArea", "AXSplitGroup", "AXTabGroup",
    ]
    /// Passive content: what it is in decides.
    private static let passive: Set<String> = ["AXGroup", "AXStaticText", "AXHeading", "AXRadioGroup", "AXList"]

    private static let everything = AXUIElementCreateSystemWide()

    /// `seen`: elements already looked at for this tap, since most points hit the same few.
    private static func look(_ p: CGPoint, _ seen: inout [(element: AXUIElement, under: Under)]) -> Under {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(everything, Float(p.x), Float(p.y), &hit) == .success, let hit else { return .other }
        if let s = seen.first(where: { CFEqual($0.element, hit) }) { return s.under }
        let (under, control) = classify(hit)
        var u = under
        if let control {
            // Parts of one control (its label and its icon) count as the same control.
            if let s = seen.first(where: { CFEqual($0.element, control) }) { u = s.under } else {
                u = .control(seen.count)
                seen.append((control, u))
            }
        }
        seen.append((hit, u))
        return u
    }

    private static func classify(_ hit: AXUIElement) -> (Under, AXUIElement?) {
        var pid: pid_t = 0
        // Never into Touch'd's own windows, such as the trust question.
        guard AXUIElementGetPid(hit, &pid) == .success, pid != getpid() else { return (.other, nil) }
        var e = hit
        for _ in 0..<6 {
            guard let role = axValue(e, kAXRoleAttribute) as? String else { return (.other, nil) }
            if controls.contains(role) {
                return axValue(e, kAXEnabledAttribute) as? Bool == false ? (.other, nil) : (.other, e)
            }
            if containers.contains(role) { return (.background, nil) }
            guard passive.contains(role) else { return (.other, nil) }
            var names: CFArray?
            if AXUIElementCopyActionNames(e, &names) == .success,
               (names as? [String])?.contains(kAXPressAction) == true { return (.other, nil) }
            guard let up = axValue(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { return (.other, nil) }
            e = up as! AXUIElement
        }
        return (.background, nil)
    }
}
