// SPDX-License-Identifier: GPL-2.0-or-later
// Menu bar item for Touch'd: status, trusted touchscreens, identify display, calibrate, return mouse after touch, large window buttons, snap taps, pause/resume, log, launch at login, quit.

import AppKit
import ServiceManagement

final class StatusMenu: NSObject, NSMenuDelegate {
    enum State { case active, waiting, paused }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin),
                                       keyEquivalent: "")
    private let status: () -> (text: String, state: State)
    private let isPaused: () -> Bool
    private let setPaused: (Bool) -> Void
    private let canIdentify: () -> Bool
    private let identify: () -> Void
    private let calibrate: () -> Void
    private let calibrateItem = NSMenuItem(title: "Calibrate Touch\u{2026}", action: #selector(calibrateTouch),
                                           keyEquivalent: "")
    private let quit: () -> Void
    private let returnMouse: () -> Bool
    private let setReturnMouse: (Bool) -> Void
    private let returnItem = NSMenuItem(title: "Return Mouse After Touch", action: #selector(toggleReturn),
                                        keyEquivalent: "")
    private let largeButtons: () -> Bool
    private let setLargeButtons: (Bool) -> Void
    private let buttonsItem = NSMenuItem(title: "Large Window Buttons", action: #selector(toggleButtons),
                                         keyEquivalent: "")
    private let snapTaps: () -> Bool
    private let setSnapTaps: (Bool) -> Void
    private let snapItem = NSMenuItem(title: "Snap Taps to Controls", action: #selector(toggleSnap), keyEquivalent: "")
    private let touchscreens: () -> [(title: String, trusted: Bool, toggle: () -> Void)]
    private let forgetTrust: () -> Void
    private let trustItem = NSMenuItem(title: "Trusted Touchscreens", action: nil, keyEquivalent: "")
    private let identifyItem = NSMenuItem(title: "Identify Display\u{2026}", action: #selector(identifyDisplay),
                                          keyEquivalent: "")

    init(status: @escaping () -> (text: String, state: State), isPaused: @escaping () -> Bool,
         setPaused: @escaping (Bool) -> Void, canIdentify: @escaping () -> Bool,
         identify: @escaping () -> Void, calibrate: @escaping () -> Void, returnMouse: @escaping () -> Bool,
         setReturnMouse: @escaping (Bool) -> Void,
         largeButtons: @escaping () -> Bool, setLargeButtons: @escaping (Bool) -> Void,
         snapTaps: @escaping () -> Bool, setSnapTaps: @escaping (Bool) -> Void,
         touchscreens: @escaping () -> [(title: String, trusted: Bool, toggle: () -> Void)],
         forgetTrust: @escaping () -> Void, quit: @escaping () -> Void) {
        self.touchscreens = touchscreens
        self.forgetTrust = forgetTrust
        self.returnMouse = returnMouse
        self.setReturnMouse = setReturnMouse
        self.largeButtons = largeButtons
        self.setLargeButtons = setLargeButtons
        self.snapTaps = snapTaps
        self.setSnapTaps = setSnapTaps
        self.status = status
        self.isPaused = isPaused
        self.setPaused = setPaused
        self.canIdentify = canIdentify
        self.identify = identify
        self.calibrate = calibrate
        self.quit = quit
        super.init()

        statusLine.isEnabled = false
        for i in [pauseItem, loginItem, identifyItem, calibrateItem, returnItem, buttonsItem, snapItem] { i.target = self }
        let log = NSMenuItem(title: "Open Log", action: #selector(openLog), keyEquivalent: "")
        log.target = self
        let q = NSMenuItem(title: "Quit Touch'd", action: #selector(quitApp), keyEquivalent: "q")
        q.target = self
        menu.items = [statusLine, .separator(), trustItem, identifyItem, calibrateItem, returnItem, buttonsItem, snapItem, pauseItem, loginItem, log, .separator(), q]
        menu.delegate = self
        trustItem.submenu = NSMenu()
        item.menu = menu
        refresh()
    }

    func refresh() {
        let (text, state) = status()
        statusLine.title = text
        pauseItem.title = isPaused() ? "Resume Touch'd" : "Pause (give screen back to macOS)"
        identifyItem.isEnabled = canIdentify()
        calibrateItem.isEnabled = canIdentify()
        returnItem.state = returnMouse() ? .on : .off
        buttonsItem.state = largeButtons() ? .on : .off
        snapItem.state = snapTaps() ? .on : .off
        let symbol: String
        switch state {
        case .active: symbol = "hand.point.up.left.fill"
        case .waiting: symbol = "hand.point.up.left"
        case .paused: symbol = "hand.raised.slash"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Touch'd: \(text)")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Touch'd: \(text)"
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    func menuWillOpen(_ menu: NSMenu) { refresh(); fillTrustMenu() }

    /// Connected touchscreens, checked when trusted; choosing one revokes trust or asks again.
    private func fillTrustMenu() {
        let list = touchscreens()
        var items = list.map { t in
            let i = NSMenuItem(title: t.title, action: #selector(toggleTrust(_:)), keyEquivalent: "")
            i.target = self
            i.state = t.trusted ? .on : .off
            i.representedObject = t.toggle
            return i
        }
        if items.isEmpty { items = [NSMenuItem(title: "No touchscreen connected", action: nil, keyEquivalent: "")] }
        let forget = NSMenuItem(title: "Forget All", action: #selector(forgetAll), keyEquivalent: "")
        forget.target = self
        trustItem.submenu?.items = items + [.separator(), forget]
    }
    @objc private func toggleTrust(_ i: NSMenuItem) { (i.representedObject as? () -> Void)?() }
    @objc private func forgetAll() { forgetTrust() }

    @objc private func identifyDisplay() { identify() }
    @objc private func calibrateTouch() { calibrate() }

    @objc private func toggleReturn() { setReturnMouse(!returnMouse()); refresh() }

    @objc private func toggleButtons() { setLargeButtons(!largeButtons()); refresh() }

    @objc private func toggleSnap() { setSnapTaps(!snapTaps()); refresh() }

    @objc private func togglePause() { setPaused(!isPaused()) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            print("launch at login change failed: \(error.localizedDescription)")
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refresh()
    }

    @objc private func openLog() {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/touchd.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            let alert = NSAlert()
            alert.messageText = "No log yet"
            alert.informativeText = "Touch'd writes ~/Library/Logs/touchd.log when started with make run."
            alert.runModal()
        }
    }

    @objc private func quitApp() { quit() }
}
