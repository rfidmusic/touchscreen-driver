// SPDX-License-Identifier: GPL-2.0-or-later
// Calibrate Touch: people tend to touch a little beside what they aim at, usually in the same
// direction everywhere on the screen. The user taps a few squares; the typical miss is saved for
// that touchscreen and taken off every touch.

import AppKit

/// The typical miss of a touchscreen's user, as a fraction of the display's width and height.
enum TouchShift {
    private static let setting = "touchShift"
    static func saved(_ key: String) -> CGPoint {
        guard let v = (UserDefaults.standard.dictionary(forKey: setting)?[key] as? [Double]), v.count == 2,
              v.allSatisfy({ abs($0) < 0.1 }) else { return .zero }
        return CGPoint(x: v[0], y: v[1])
    }
    static func set(_ key: String, _ s: CGPoint) {
        var all = UserDefaults.standard.dictionary(forKey: setting) ?? [:]
        all[key] = [s.x, s.y]
        UserDefaults.standard.set(all, forKey: setting)
    }

    /// `p` with the miss taken off. Fades out toward the edges, so that every edge and corner of
    /// the display can still be reached.
    static func correct(_ p: CGPoint, by s: CGPoint, on b: CGRect) -> CGPoint {
        func axis(_ v: Double, _ lo: Double, _ hi: Double, _ miss: Double) -> Double {
            guard miss != 0 else { return v }
            return v - miss * max(0, min(1, min(v - lo, hi - v) / (4 * abs(miss))))
        }
        return CGPoint(x: axis(p.x, b.minX, b.maxX, s.x * b.width), y: axis(p.y, b.minY, b.maxY, s.y * b.height))
    }

    /// The typical miss in points, or nil if the taps are too far off or too uneven to tell.
    static func typical(_ misses: [CGPoint]) -> CGPoint? {
        guard misses.count >= 8 else { return nil }
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return (s[(s.count - 1) / 2] + s[s.count / 2]) / 2 }
        let m = CGPoint(x: median(misses.map { $0.x }), y: median(misses.map { $0.y }))
        let spread = median(misses.map { hypot($0.x - m.x, $0.y - m.y) })
        return hypot(m.x, m.y) <= 40 && spread <= 25 ? m : nil
    }
}

final class TouchCalibration {
    private final class View: NSView {
        var target: CGPoint?, title = "", detail = ""
        override var isFlipped: Bool { true }
        override func draw(_ r: NSRect) {
            NSColor(white: 0.08, alpha: 1).setFill(); bounds.fill()
            for (s, size, y) in [(title, 34.0, 0.29), (detail, 20.0, 0.29 + 50 / bounds.height)] {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                                                        .foregroundColor: NSColor(white: 0.75, alpha: 1)]
                let w = (s as NSString).size(withAttributes: a).width
                (s as NSString).draw(at: CGPoint(x: bounds.midX - w / 2, y: bounds.height * y), withAttributes: a)
            }
            guard let t = target else { return }
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: CGRect(x: t.x - 7, y: t.y - 7, width: 14, height: 14), xRadius: 4, yRadius: 4).fill()
        }
    }

    static let patience = 20.0

    private let bounds: CGRect
    private let done: (CGPoint?) -> Void
    private var targets: [CGPoint] = []   // in the display's own coordinates
    private var misses: [CGPoint] = []
    private var window: NSWindow?
    private let view = View()
    private var timer: Timer?
    private var finished = false

    /// `done` gets the typical miss as a fraction of the display, or nil if nothing was measured.
    init(display bounds: CGRect, done: @escaping (CGPoint?) -> Void) {
        self.bounds = bounds
        self.done = done
    }

    func start() {
        for y in [0.15, 0.55, 0.85] { for x in [0.12, 0.38, 0.62, 0.88] {
            targets.append(CGPoint(x: (x * bounds.width).rounded(), y: (y * bounds.height).rounded()))
        } }
        targets.shuffle()
        let top = CGDisplayBounds(CGMainDisplayID()).height   // Cocoa's origin is at the bottom left
        let f = CGRect(x: bounds.minX, y: top - bounds.maxY, width: bounds.width, height: bounds.height)
        let w = NSWindow(contentRect: f, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(f, display: false)
        w.level = .screenSaver
        w.ignoresMouseEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isReleasedWhenClosed = false
        w.contentView = view
        w.orderFrontRegardless()
        window = w
        next()
    }

    /// A finger went down here (uncorrected, global display points).
    func touched(_ p: CGPoint) {
        guard !finished, misses.count < targets.count else { return }
        let t = targets[misses.count], miss = CGPoint(x: p.x - bounds.minX - t.x, y: p.y - bounds.minY - t.y)
        guard hypot(miss.x, miss.y) < 120 else { return }   // a stray touch, not an attempt
        misses.append(miss)
        next()
    }

    func cancel() { finish(nil) }

    private func next() {
        timer?.invalidate()
        guard misses.count < targets.count else { return report() }
        view.target = targets[misses.count]
        view.title = "Tap the red square   \(misses.count + 1) of \(targets.count)"
        view.detail = "Tap as you normally do. To stop, wait \(Int(Self.patience)) seconds."
        view.needsDisplay = true
        timer = Timer.scheduledTimer(withTimeInterval: Self.patience, repeats: false) { [weak self] _ in self?.cancel() }
    }

    private func report() {
        let m = TouchShift.typical(misses)
        view.target = nil
        view.title = m == nil ? "Not changed" : "\u{2713} Calibrated"
        view.detail = m == nil ? "The taps were too uneven to use. Please try again." : "Touches now land closer to where you aim."
        view.needsDisplay = true
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.finish(m.map { CGPoint(x: $0.x / self.bounds.width, y: $0.y / self.bounds.height) })
        }
    }

    private func finish(_ s: CGPoint?) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        window?.orderOut(nil)
        window = nil
        done(s)
    }
}
