// SPDX-License-Identifier: GPL-2.0-or-later
// Tap-to-identify: find out which display a touchscreen sits on.
//
// Each display in turn shows "Touch this screen" for a few seconds. The first touch while a
// display shows it picks that display. A short blank gap between displays keeps a touch that
// comes a little late from landing on the next one. Touchscreen-looking displays (external,
// not the main one) go first. With only one display there is nothing to ask.

import AppKit

final class DisplayIdentifier {
    private let touchscreen: String
    private let done: (CGDirectDisplayID?) -> Void
    private var order: [CGDirectDisplayID] = []
    private var step = 0
    private var showing: CGDirectDisplayID?
    private var window: NSWindow?
    private var timer: Timer?
    private var finished = false

    static let showTime = 3.0, gapTime = 0.6, rounds = 3

    init(touchscreen: String, done: @escaping (CGDirectDisplayID?) -> Void) {
        self.touchscreen = touchscreen
        self.done = done
    }

    func start() {
        let all = DisplayMap.onlineDisplays()
        func rank(_ d: CGDirectDisplayID) -> Int {
            CGDisplayIsBuiltin(d) != 0 ? 2 : CGDisplayIsMain(d) != 0 ? 1 : 0
        }
        order = all.sorted { (rank($0), CGDisplayBounds($0).minX) < (rank($1), CGDisplayBounds($1).minX) }
        if order.count == 1 { finish(order[0]); return }
        if order.isEmpty { finish(nil); return }
        next()
    }

    /// A finger went down on the touchscreen.
    func touched() {
        guard let d = showing else { return }
        confirm(d)
    }

    func cancel() { finish(nil, report: false) }

    private func next() {
        guard !finished else { return }
        if step >= order.count * Self.rounds { finish(nil); return }
        let d = order[step % order.count]
        step += 1
        show(d, title: "Touch this screen",
             detail: "Setting up \(touchscreen). If this is not the touchscreen, wait.")
        showing = d
        timer = Timer.scheduledTimer(withTimeInterval: Self.showTime, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.showing = nil
            self.close()
            self.timer = Timer.scheduledTimer(withTimeInterval: Self.gapTime, repeats: false) { [weak self] _ in
                self?.next()
            }
        }
    }

    private func confirm(_ d: CGDirectDisplayID) {
        timer?.invalidate()
        showing = nil
        show(d, title: "\u{2713} This screen", detail: "\(touchscreen) now controls this display.")
        timer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in self?.finish(d) }
    }

    private func finish(_ d: CGDirectDisplayID?, report: Bool = true) {
        guard !finished else { return }
        finished = true
        timer?.invalidate()
        showing = nil
        close()
        if report { done(d) } else { done(nil) }
    }

    private func close() {
        window?.orderOut(nil)
        window = nil
    }

    private func show(_ d: CGDirectDisplayID, title: String, detail: String) {
        close()
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == d
        }) else { return }
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.setFrame(screen.frame, display: false)
        w.level = .screenSaver
        w.isOpaque = false
        w.backgroundColor = NSColor(white: 0, alpha: 0.78)
        w.ignoresMouseEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        w.isReleasedWhenClosed = false

        let big = NSTextField(labelWithString: title)
        big.font = .systemFont(ofSize: min(screen.frame.width / 12, 110), weight: .bold)
        big.textColor = .white
        big.alignment = .center
        let small = NSTextField(labelWithString: detail)
        small.font = .systemFont(ofSize: min(screen.frame.width / 50, 28), weight: .regular)
        small.textColor = NSColor(white: 0.8, alpha: 1)
        small.alignment = .center
        let brand = NSTextField(labelWithString: "Touch'd")
        brand.font = .systemFont(ofSize: 18, weight: .semibold)
        brand.textColor = NSColor(white: 0.6, alpha: 1)
        let stack = NSStackView(views: [big, small, brand])
        stack.orientation = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                                     stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)])
        w.contentView = content
        w.orderFrontRegardless()
        window = w
    }
}
