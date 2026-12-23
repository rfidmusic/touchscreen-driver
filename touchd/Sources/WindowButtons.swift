// SPDX-License-Identifier: GPL-2.0-or-later
// Large window buttons for touch: a tap on or near a window's close, minimize and zoom buttons
// shows finger-sized copies there. Tapping one presses the real button through the accessibility
// API, so the app reacts as usual (for example, asks to save). Needs Accessibility permission.
//
// Points are global display points with the origin at the top left, as in CGEvent and accessibility.

import AppKit
import ApplicationServices

final class WindowButtons {
    static let key = "largeWindowButtons"
    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.key); if !newValue { hide() } }
    }

    enum Kind: CaseIterable {
        case close, minimize, zoom
        var attribute: String {
            switch self {
            case .close: return kAXCloseButtonAttribute
            case .minimize: return kAXMinimizeButtonAttribute
            case .zoom: return kAXZoomButtonAttribute
            }
        }
        var look: (symbol: String, label: String, color: NSColor) {
            switch self {
            case .close: return ("xmark", "Close window", .systemRed)
            case .minimize: return ("minus", "Minimize window", .systemYellow)
            case .zoom: return ("arrow.up.left.and.arrow.down.right", "Zoom window", .systemGreen)
            }
        }
    }
    struct Target { let kind: Kind; let element: AXUIElement; let frame: CGRect; let enabled: Bool }

    /// How far from the real buttons a tap still counts: about half a fingertip.
    static let reach = 12.0
    static let size = 60.0, gap = 16.0, padding = 14.0, showTime = 4.0

    private var panel: NSPanel?
    private var shownFrame = CGRect.null
    private var timer: Timer?

    init() {
        // A hung app must not hold up touch input.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.25)
    }

    /// A finger went down: anywhere but on the large buttons puts them away.
    func touchBegan(at p: CGPoint) { if !shownFrame.contains(p) { hide() } }

    /// Show the large buttons if `p` is on or near a window's real ones. False: treat as a normal tap.
    func show(for p: CGPoint) -> Bool {
        guard enabled, !shownFrame.contains(p) else { return false }
        let targets = Self.targets(near: p)
        guard !targets.isEmpty else { return false }
        present(targets)
        print("window buttons: shown")
        return true
    }

    func hide() {
        timer?.invalidate(); timer = nil
        panel?.orderOut(nil); panel = nil
        shownFrame = .null
    }

    // MARK: finding the real buttons

    private struct Window { let pid: pid_t; let bounds: CGRect }

    /// Visible app windows, front to back. Menu bar, Dock and other system layers are left out.
    private static func windows() -> [Window] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        return ((info as? [[String: Any]]) ?? []).compactMap { w in
            guard let layer = w[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                  let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: d) else { return nil }
            return Window(pid: pid, bounds: b)
        }
    }

    static func targets(near p: CGPoint) -> [Target] {
        let all = windows()
        // The finger may land just outside the window's corner. Only taps near a top corner go on
        // to accessibility, which is slower, so other taps are not delayed.
        guard let i = all.firstIndex(where: { $0.bounds.insetBy(dx: -reach, dy: -reach).contains(p) }) else { return [] }
        let w = all[i], b = w.bounds
        guard p.y < b.minY + 60, p.x < b.minX + 120 || p.x > b.maxX - 120 else { return [] }

        let app = AXUIElementCreateApplication(w.pid)
        guard let list = axValue(app, kAXWindowsAttribute) as? [AXUIElement],
              let win = list.first(where: { frame($0).map { close($0, b) } ?? false }),
              axValue(win, "AXFullScreen") as? Bool != true else { return [] }   // buttons hidden there
        let found = Kind.allCases.compactMap { k -> Target? in
            guard let v = axValue(win, k.attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            let e = v as! AXUIElement
            guard let f = frame(e), !f.isEmpty else { return nil }
            return Target(kind: k, element: e, frame: f, enabled: axValue(e, kAXEnabledAttribute) as? Bool ?? true)
        }
        let area = found.reduce(CGRect.null) { $0.union($1.frame) }
        // Another window may cover the buttons.
        guard !found.isEmpty, area.insetBy(dx: -reach, dy: -reach).contains(p),
              !all[..<i].contains(where: { $0.bounds.contains(CGPoint(x: area.midX, y: area.midY)) }) else { return [] }
        return found
    }

    private static func close(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }
    private static func frame(_ e: AXUIElement) -> CGRect? {
        var at = CGPoint.zero, size = CGSize.zero
        guard let p = axValue(e, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = axValue(e, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &at), AXValueGetValue(s as! AXValue, .cgSize, &size)
        else { return nil }
        return CGRect(origin: at, size: size)
    }

    // MARK: the large buttons

    private final class BigButton: NSButton {
        var press: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc func pressed() { press?() }
    }

    func present(_ targets: [Target]) {
        hide()
        let n = Double(targets.count), s = Self.size, pad = Self.padding
        let area = targets.reduce(CGRect.null) { $0.union($1.frame) }
        var f = CGRect(x: area.minX - pad, y: area.minY - pad,
                       width: n * s + (n - 1) * Self.gap + 2 * pad, height: s + 2 * pad)
        // Keep it on the display the buttons are on.
        var id = CGDirectDisplayID(), count: UInt32 = 0
        if CGGetDisplaysWithPoint(CGPoint(x: area.midX, y: area.midY), 1, &id, &count) == .success, count > 0 {
            let d = CGDisplayBounds(id)
            f.origin.x = max(d.minX, min(f.minX, d.maxX - f.width))
            f.origin.y = max(d.minY, min(f.minY, d.maxY - f.height))
        }
        let top = CGDisplayBounds(CGMainDisplayID()).height   // Cocoa's origin is at the bottom left
        let w = NSPanel(contentRect: CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.level = .popUpMenu
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let back = NSVisualEffectView(frame: CGRect(origin: .zero, size: f.size))
        back.material = .hudWindow
        back.state = .active
        back.wantsLayer = true
        back.layer?.cornerRadius = f.height / 2
        back.layer?.masksToBounds = true
        for (i, t) in targets.sorted(by: { $0.frame.minX < $1.frame.minX }).enumerated() {
            let look = t.kind.look
            let b = BigButton(frame: CGRect(x: pad + Double(i) * (s + Self.gap), y: pad, width: s, height: s))
            b.isBordered = false
            b.title = ""
            b.imagePosition = .imageOnly
            b.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: look.label)?
                .withSymbolConfiguration(.init(pointSize: 24, weight: .bold))
            b.contentTintColor = NSColor(white: 0, alpha: 0.65)
            b.setAccessibilityLabel(look.label)
            b.wantsLayer = true
            b.layer?.cornerRadius = s / 2
            b.layer?.backgroundColor = (t.enabled ? look.color : .systemGray).cgColor
            b.isEnabled = t.enabled
            b.target = b
            b.action = #selector(BigButton.pressed)
            b.press = { [weak self] in
                self?.hide()
                let r = AXUIElementPerformAction(t.element, kAXPressAction as CFString)
                // A slow app may answer late although the press worked.
                print("window buttons: \(t.kind) " + (r == .success || r == .cannotComplete ? "pressed" : "failed (\(r.rawValue))"))
            }
            back.addSubview(b)
        }
        w.contentView = back
        w.orderFrontRegardless()
        panel = w
        shownFrame = f
        timer = Timer.scheduledTimer(withTimeInterval: Self.showTime, repeats: false) { [weak self] _ in self?.hide() }
    }
}
