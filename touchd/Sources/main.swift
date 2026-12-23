// SPDX-License-Identifier: GPL-2.0-or-later
// Touch'd: user-space driver for USB touchscreens on macOS.
//
// Works with any touchscreen that is HID compliant (the "HID-compliant touch screen" class
// Windows uses): its report format comes from its own report descriptor (TouchHID.swift).
// Takes exclusive control (seize) of each touchscreen, so macOS stops treating it as a mouse,
// then runs the gesture engine and posts mouse/scroll/key events on the touchscreen's display.
// Asks once whether each new touchscreen can be trusted (Trust.swift).
// Which display a touchscreen controls is set by tap-to-identify (Identify.swift) and saved.
//
//   touchd                     run
//   touchd --display NAME      use the display whose name contains NAME for every touchscreen
//   touchd --list-displays     list displays
//   touchd --dry-run           print actions instead of posting them (devices not seized)
//   touchd --log               log device and gesture events (no touch positions)
//   touchd --replay FILE [--descriptor HEXFILE]
//                              feed a hidlog capture through the engine, print actions
//                              (descriptor defaults to the ILITEK one in Tests/hid)
//
// Needs Input Monitoring (read the devices) and Accessibility (post events).

import AppKit
import Security
import CoreGraphics
import ApplicationServices
import Foundation
import IOKit.hid
import ServiceManagement

// MARK: arguments

var displayOverride: String?
var dryRun = false
var logActions = false
var touchSubtype = false
var replayPath: String?
var descriptorPath = "Tests/hid/ilitek-touch.hex"
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--display": displayOverride = args.isEmpty ? nil : args.removeFirst()
    case "--dry-run": dryRun = true
    case "--log": logActions = true
    case "--touch-subtype": touchSubtype = true
    case "--replay": replayPath = args.isEmpty ? nil : args.removeFirst()
    case "--descriptor": if !args.isEmpty { descriptorPath = args.removeFirst() }
    case "--launch-at-login":   // on | off | status: change or show the login item, then quit
        let v = args.isEmpty ? "status" : args.removeFirst()
        let svc = SMAppService.mainApp
        do {
            if v == "on" { try svc.register() } else if v == "off" { try svc.unregister() }
            print("launch at login: \(svc.status.rawValue) (0 not registered, 1 enabled, 2 requires approval, 3 not found)")
            exit(0)
        } catch {
            let e = error as NSError
            print("launch at login \(v) failed: \(e.domain) \(e.code) \(e.localizedDescription) \(e.userInfo)")
            exit(1)
        }
    case "--list-displays":
        for s in NSScreen.screens {
            let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
            let b = CGDisplayBounds(id)
            print("\(id)  \(s.localizedName)  origin=(\(Int(b.minX)),\(Int(b.minY))) size=\(Int(b.width))x\(Int(b.height))")
        }
        exit(0)
    default:
        if !a.hasPrefix("-psn") { print("unknown argument \(a)"); exit(2) }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)

func displayName(_ id: CGDirectDisplayID) -> String {
    NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) == id
    }?.localizedName ?? "display \(id)"
}

func findDisplay(named name: String) -> CGDirectDisplayID? {
    // An exact name wins; otherwise a partial match, only when it is unambiguous.
    let exact = NSScreen.screens.filter { $0.localizedName.caseInsensitiveCompare(name) == .orderedSame }
    let partial = NSScreen.screens.filter { $0.localizedName.localizedCaseInsensitiveContains(name) }
    guard let s = exact.first ?? (partial.count == 1 ? partial.first : nil) else { return nil }
    return s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
}

// MARK: output

let output = EventOutput()
output.markAsTouch = touchSubtype
if touchSubtype { print("experimental: mouse events marked as touch (subtype 3)") }
let cursorReturn = CursorReturn(output)
let windowButtons = WindowButtons()
let tapSnap = TapSnap()

func makeEngine() -> GestureEngine {
    let engine = GestureEngine { action in
        // Positions are printed only in dry-run/replay. Live --log prints the action kind only,
        // so a log never records where someone tapped (e.g. on an on-screen keyboard).
        if dryRun || replayPath != nil {
            print("action: \(action)")
        } else {
            if logActions {
                switch action {
                case .leftDrag, .scroll(_, _, .changed, _): break
                default:
                    let kind = "\(action)".prefix { $0 != "(" }
                    print(String(format: "%.3f action: ", ProcessInfo.processInfo.systemUptime) + kind)
                }
            }
            output.perform(action)
        }
    }
    if !dryRun && replayPath == nil {
        engine.interceptTap = { windowButtons.show(for: CGPoint(x: $0.x, y: $0.y)) }
        engine.adjustTap = { p in
            let q = tapSnap.adjust(CGPoint(x: p.x, y: p.y))
            return Point(x: q.x, y: q.y)
        }
    }
    return engine
}

// MARK: replay mode

if let path = replayPath {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("cannot read \(path)"); exit(1)
    }
    let hexText = (try? String(contentsOfFile: descriptorPath, encoding: .utf8)) ?? ""
    let c = Array(hexText.trimmingCharacters(in: .whitespacesAndNewlines))
    let desc = stride(from: 0, to: max(c.count - 1, 0), by: 2).compactMap { UInt8(String(c[$0...$0 + 1]), radix: 16) }
    guard let layout = TouchLayout(descriptor: desc) else { print("no touch layout in \(descriptorPath)"); exit(1) }
    let decoder = TouchDecoder(layout)
    let b = displayOverride.flatMap(findDisplay(named:)).map(CGDisplayBounds)
        ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let engine = makeEngine()
    var n = 0
    for line in text.split(separator: "\n") {
        guard let r = line.range(of: ":", options: [], range: (line.range(of: "len=")?.upperBound ?? line.endIndex)..<line.endIndex),
              let ms = Double(line.split(separator: " ").first ?? "") else { continue }
        let bytes = line[r.upperBound...].split(separator: " ").compactMap { UInt8($0, radix: 16) }
        bytes.withUnsafeBufferPointer { buf in
            guard let f = decoder.feed(buf) else { return }
            let fingers = f.contacts.filter { $0.tip }.sorted { $0.id < $1.id }.map {
                Point(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height)
            }
            engine.update(fingers, at: ms / 1000)
            n += 1
        }
    }
    engine.update([], at: .greatestFiniteMagnitude)
    print("replayed \(n) frames")
    exit(0)
}

// MARK: permissions

/// What is still missing, or nil when Touch'd may run. Prompts once for each permission.
var prompted = false
func missingPermission() -> String? {
    if IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted {
        if !prompted { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }
        prompted = true
        return "Needs Input Monitoring"
    }
    if !dryRun {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !prompted] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            prompted = true
            return "Needs Accessibility"
        }
    }
    return nil
}

// MARK: touchscreens

final class Interface {
    let ref: IOHIDDevice
    let layout: TouchLayout?   // nil: a non-touch interface of the same device (mouse fallback)
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    var open = false
    var lastResult: IOReturn?   // of opening it, so retries log only changes
    init(_ ref: IOHIDDevice, layout: TouchLayout?) { self.ref = ref; self.layout = layout }
    // Stop report delivery before the buffer (and the Screen the callback points to) goes away.
    deinit {
        IOHIDDeviceRegisterInputReportCallback(ref, buffer, 4096, nil, nil)
        if open { IOHIDDeviceClose(ref, IOOptionBits(kIOHIDOptionsTypeNone)) }
        buffer.deallocate()
    }
}

/// One physical touchscreen: its touch interface, any sibling interfaces, its own gesture
/// engine and the display it controls.
final class Screen {
    let key: String
    let name: String
    let touch: Interface
    var siblings: [Interface] = []
    let decoder: TouchDecoder
    let engine = makeEngine()
    var bounds: CGRect?
    var identifier: DisplayIdentifier?
    var calibration: TouchCalibration?
    var shift = CGPoint.zero   // see TouchShift
    var fingersDown = false
    let fingerprint: String
    /// The user's answer; nil until given. Dry-run posts nothing, so it does not ask.
    var trust: Bool?
    /// When an interface was last added or opened: until then macOS may have had its input.
    var lastLoose = ProcessInfo.processInfo.systemUptime
    /// Every pointer interface is seized, and none is newer than a second, so macOS gets no input
    /// from this device and it cannot click its own Trust button.
    var held: Bool {
        interfaces.allSatisfy { $0.open } && ProcessInfo.processInfo.systemUptime - lastLoose >= 1
    }

    init(_ touch: Interface, layout: TouchLayout) {
        self.touch = touch
        key = TouchHID.key(touch.ref)
        name = TouchHID.name(touch.ref)
        decoder = TouchDecoder(layout)
        fingerprint = TouchTrust.fingerprint(touch.ref)
        trust = dryRun ? true : TouchTrust.decision(fingerprint)
        shift = TouchShift.saved(key)
    }
    /// Take down a question shown on a display for this touchscreen.
    func cancelQuestions() { identifier?.cancel(); calibration?.cancel() }
    var interfaces: [Interface] { [touch] + siblings }

    var display: CGDirectDisplayID? {
        if let n = displayOverride { return findDisplay(named: n) }
        return DisplayMap.display(for: key)
    }
    func refreshBounds() {
        let nb = display.map(CGDisplayBounds)
        if nb != bounds {
            if nb == nil { engine.cancel() }
            calibration?.cancel()   // its squares are in the wrong place now
            bounds = nb
            print("\(name): display \(nb.map { "\($0)" } ?? "none")")
        }
    }

    func handle(_ frame: TouchFrame, at t: Double) {
        let down = frame.contacts.contains { $0.tip }
        defer { fingersDown = down }
        if let idf = identifier {
            if down && !fingersDown { idf.touched() }
            return
        }
        guard let b = bounds else { engine.cancel(); return }
        let raw = frame.contacts.filter { $0.tip }.sorted { $0.id < $1.id }.map {
            CGPoint(x: b.minX + $0.x * b.width, y: b.minY + $0.y * b.height)
        }
        if let c = calibration {
            if down && !fingersDown { c.touched(raw[0]) }
            return
        }
        let fingers = raw.map { p -> Point in
            let q = TouchShift.correct(p, by: shift, on: b)
            return Point(x: q.x, y: q.y)
        }
        if !dryRun && down && !fingersDown {
            cursorReturn.began(on: b)
            windowButtons.touchBegan(at: CGPoint(x: fingers[0].x, y: fingers[0].y))
        }
        engine.update(fingers, at: t)
        if !dryRun && !down && fingersDown { cursorReturn.ended(on: b) }
    }
}

var screens: [Screen] = []
var strays: [Interface] = []   // non-touch interfaces seen before their touchscreen
var paused = false
/// True while an app in `yieldToApps` runs: it reads the touchscreen itself, so Touch'd lets go.
var yielded = false
var statusMenu: StatusMenu?
var permissionProblem: String?
var unparsedLogged = 0

let reportCallback: IOHIDReportCallback = { context, _, _, _, _, report, length in
    guard !paused && !yielded, let context else { return }
    let s = Unmanaged<Screen>.fromOpaque(context).takeUnretainedValue()
    guard s.trust == true else { return }
    guard let frame = s.decoder.feed(UnsafeBufferPointer(start: report, count: length)) else {
        if logActions && unparsedLogged < 20 && length > 0 && (!s.decoder.layout.usesReportIDs || report[0] != s.decoder.layout.reportID) {
            unparsedLogged += 1
            print("\(s.name): other report, \(length) bytes, id \(report[0])")
        }
        return
    }
    s.handle(frame, at: ProcessInfo.processInfo.systemUptime)
}

/// Open one interface, if it should be open now: seized (macOS gets nothing from it) unless
/// dry-run. A touchscreen waiting for the trust answer is seized but not read, even while
/// yielded, so that it cannot click Trust itself. A refused one is left to macOS.
func openInterface(_ i: Interface, of s: Screen) {
    guard !i.open, permissionProblem == nil, !paused, s.trust != false, !yielded || s.trust == nil else { return }
    let mode = dryRun ? IOOptionBits(kIOHIDOptionsTypeNone) : IOOptionBits(kIOHIDOptionsTypeSeizeDevice)
    let r = IOHIDDeviceOpen(i.ref, mode)
    i.open = r == kIOReturnSuccess
    s.lastLoose = ProcessInfo.processInfo.systemUptime
    if i.open || i.lastResult != r { print(String(format: "%@ %@ interface: open %@ (0x%08x)", s.name, i.layout != nil ? "touch" : "other",
                 i.open ? (dryRun ? "shared" : "seized") : "FAILED", r)) }
    i.lastResult = r
    if i.open, s.trust == true, let L = i.layout {
        IOHIDDeviceRegisterInputReportCallback(i.ref, i.buffer, 4096, reportCallback,
                                               Unmanaged.passUnretained(s).toOpaque())
        TouchHID.requestMultitouch(i.ref, L, log: true, dryRun: dryRun)
    }
}

func closeInterface(_ i: Interface) {
    guard i.open else { return }
    IOHIDDeviceClose(i.ref, IOOptionBits(kIOHIDOptionsTypeNone))
    i.open = false
}

var active: Bool { !paused && !yielded && permissionProblem == nil }

func openAll() {
    for s in screens { s.interfaces.forEach { openInterface($0, of: s) } }
}
func closeAll() {
    cursorReturn.reset()
    windowButtons.hide()
    for s in screens { s.engine.cancel(); s.interfaces.forEach(closeInterface) }
}

/// Pause: give the screens back to macOS (its default mouse-like handling).
func setPaused(_ p: Bool) {
    guard p != paused else { return }
    paused = p
    if p {
        screens.forEach { $0.cancelQuestions() }
        closeTrustPrompt()
        closeAll()
        print("paused: macOS handles the touchscreens")
    } else {
        openAll()
        print("resumed")
        askTrust()
        identifyMissing()
    }
    statusMenu?.refresh()
}

// MARK: trust

var trustPrompt: (prompt: TrustPrompt, screen: Screen, id: UUID)?

func closeTrustPrompt() {
    trustPrompt?.prompt.close()
    trustPrompt = nil
}

var trustRetry = false

/// Ask about the next touchscreen the user has not decided on (one at a time), once it is held.
func askTrust() {
    guard trustPrompt == nil, permissionProblem == nil, !paused,
          screens.contains(where: { $0.trust == nil }) else { return }
    openAll()
    guard let s = screens.first(where: { $0.trust == nil && $0.held }) else {
        guard !trustRetry else { return }
        trustRetry = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { trustRetry = false; askTrust() }
        return
    }
    print("\(s.name) (\(s.key)): asking whether to trust it")
    let id = UUID()
    trustPrompt = (TrustPrompt(name: s.name, key: s.key) { v in
        if !v { trustPrompt = nil; setTrust(s, false); return }
        // The click counts only if the device was held then and nothing new shows up within a
        // second: a mouse interface macOS saw before Touch'd may have made the click. Pause,
        // unplug and Forget All clear trustPrompt, which voids the answer.
        let clicked = ProcessInfo.processInfo.systemUptime, heldAtClick = s.held
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard trustPrompt?.id == id else { return }
            trustPrompt = nil
            if heldAtClick && s.held && s.lastLoose < clicked {
                setTrust(s, true)
            } else {
                print("\(s.name): not fully held when Trust was clicked, asking again")
                askTrust()
            }
        }
    }, s, id)
}

/// Save the answer and apply it to every connected touchscreen it covers.
func setTrust(_ s: Screen, _ trusted: Bool) {
    TouchTrust.set(s.fingerprint, trusted)
    print("\(s.name) (\(s.key)): \(trusted ? "trusted" : "not trusted, left to macOS")")
    applyTrust(to: screens.filter { $0.fingerprint == s.fingerprint }, trusted)
}

/// Menu "Forget All": every touchscreen is asked about again.
func forgetTrust() {
    TouchTrust.forgetAll()
    print("trust: all touchscreens forgotten")
    closeTrustPrompt()
    applyTrust(to: screens, nil)
}

func applyTrust(to changed: [Screen], _ trust: Bool?) {
    cursorReturn.reset()
    for s in changed {
        s.engine.cancel()
        s.trust = trust
        s.fingersDown = false
        s.cancelQuestions()
        s.interfaces.forEach(closeInterface)   // reopened below in the mode the answer calls for
    }
    openAll()
    askTrust()
    identifyMissing()
    statusMenu?.refresh()
}

// MARK: tap-to-identify

var identifyQueue: [Screen] = []

/// Menu "Identify Display…": ask again for every connected touchscreen, one after another.
func identifyAll() {
    let trusted = screens.filter { $0.trust == true }
    guard active, !screens.contains(where: { $0.identifier != nil }), !trusted.isEmpty else { return }
    identifyQueue = Array(trusted.dropFirst())
    identify(trusted[0])
}

/// Ask which display a touchscreen is on: each display shows "Touch this screen" in turn.
func identify(_ s: Screen) {
    guard s.identifier == nil, s.calibration == nil, active, s.trust == true else { return }
    s.engine.cancel()
    print("\(s.name): identifying its display")
    let idf = DisplayIdentifier(touchscreen: s.name) { [weak s] id in
        guard let s else { return }
        s.identifier = nil
        if let id {
            DisplayMap.set(s.key, id)
            print("\(s.name): controls \(displayName(id))")
        } else {
            print("\(s.name): no display chosen")
        }
        s.refreshBounds()
        statusMenu?.refresh()
        // Next touchscreen waiting to be identified, if any.
        DispatchQueue.main.async {
            identifyQueue.removeAll { q in !screens.contains { $0 === q } }
            if !identifyQueue.isEmpty { identify(identifyQueue.removeFirst()) } else { identifyMissing() }
        }
    }
    s.identifier = idf
    idf.start()
    statusMenu?.refresh()
}

/// Start identifying for touchscreens with no saved display (one at a time).
func identifyMissing() {
    guard displayOverride == nil, active, !screens.contains(where: { $0.identifier != nil }) else { return }
    if let s = screens.first(where: { $0.trust == true && DisplayMap.saved($0.key) == nil }) { identify(s) }
}

// MARK: calibration

/// Menu "Calibrate Touch…": every trusted touchscreen with a display, one after another.
func calibrateAll() {
    guard active, !screens.contains(where: { $0.identifier != nil || $0.calibration != nil }) else { return }
    calibrate(screens.filter { $0.trust == true && $0.bounds != nil })
}
func calibrate(_ queue: [Screen]) {
    guard active, let s = queue.first, let b = s.bounds, s.trust == true, s.identifier == nil,
          screens.contains(where: { $0 === s }) else { return }
    s.engine.cancel()
    windowButtons.hide()
    let c = TouchCalibration(display: b) { [weak s] shift in
        guard let s else { return }
        s.calibration = nil
        if let shift {
            s.shift = shift
            TouchShift.set(s.key, shift)
        }
        print("\(s.name): \(shift == nil ? "not calibrated" : "calibrated")")
        guard shift != nil else { return }   // stopped or failed: do not go on to the next one
        DispatchQueue.main.async { calibrate(Array(queue.dropFirst())) }
    }
    s.calibration = c
    c.start()
}

// MARK: status

func statusText() -> (text: String, state: StatusMenu.State) {
    if let p = permissionProblem { return ("\(p) (System Settings > Privacy & Security)", .waiting) }
    if paused { return ("Paused: macOS handles the touchscreen", .paused) }
    if yielded { return ("Off while \(yieldedTo ?? "another app") uses the touchscreen", .paused) }
    guard !screens.isEmpty else { return ("Waiting for a touchscreen", .waiting) }
    var lines: [String] = []
    var state = StatusMenu.State.active
    for s in screens {
        if s.trust == nil {
            lines.append("\(s.name): waiting for you to trust it"); state = .waiting
        } else if s.trust == false {
            lines.append("\(s.name): not trusted, left to macOS"); state = .waiting
        } else if s.identifier != nil {
            lines.append("\(s.name): touch the screen showing \u{201C}Touch this screen\u{201D}"); state = .waiting
        } else if !s.touch.open {
            lines.append("\(s.name): could not open"); state = .waiting
        } else if let d = s.display, s.bounds != nil {
            lines.append("\(s.name): active on \(displayName(d))")
        } else if DisplayMap.saved(s.key) == nil && displayOverride == nil {
            lines.append("\(s.name): display not set (Identify Display\u{2026})"); state = .waiting
        } else {
            lines.append("\(s.name): its display is not connected"); state = .waiting
        }
    }
    return (lines.joined(separator: "; "), state)
}

// MARK: HID matching

/// One manager matches touch screen interfaces. Each touchscreen product then gets a manager of
/// its own matching all its interfaces, so its mouse fallback interface is seized too (only
/// interfaces at the same USB location are taken). Matching is never changed on a manager:
/// that would make it report every device again as new objects.
func makeManager(_ matching: [[String: Int]]) -> IOHIDManager {
    let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatchingMultiple(m, matching as CFArray)
    IOHIDManagerRegisterDeviceMatchingCallback(m, matchCallback, nil)
    IOHIDManagerRegisterDeviceRemovalCallback(m, removeCallback, nil)
    IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    return m
}
var siblingManagers: [String: IOHIDManager] = [:]

func known(_ dev: IOHIDDevice) -> Bool {
    let id = TouchHID.id(dev)
    return screens.contains { s in s.interfaces.contains { TouchHID.id($0.ref) == id } }
        || strays.contains { TouchHID.id($0.ref) == id }
}

let matchCallback: IOHIDDeviceCallback = { _, _, _, dev in
    guard !known(dev) else { return }
    if let L = TouchHID.layout(dev) {
        let s = Screen(Interface(dev, layout: L), layout: L)
        // Sibling interfaces seen earlier join this screen.
        s.siblings = strays.filter { TouchHID.sameDevice($0.ref, dev) }
        strays.removeAll { TouchHID.sameDevice($0.ref, dev) }
        screens.append(s)
        print(String(format: "touchscreen: %@ (%@), %d contacts", s.name, s.key, L.fingers.count))
        let product = String(s.key.prefix(9))
        if siblingManagers[product] == nil {
            let v = TouchHID.int(dev, kIOHIDVendorIDKey), p = TouchHID.int(dev, kIOHIDProductIDKey)
            siblingManagers[product] = makeManager([[kIOHIDVendorIDKey: v, kIOHIDProductIDKey: p]])
        }
        s.refreshBounds()
        s.interfaces.forEach { openInterface($0, of: s) }
        askTrust()
        identifyMissing()
    } else if TouchHID.isPointer(dev) {
        let i = Interface(dev, layout: nil)
        if let s = screens.first(where: { TouchHID.sameDevice($0.touch.ref, dev) }) {
            s.siblings.append(i)
            s.lastLoose = ProcessInfo.processInfo.systemUptime
            openInterface(i, of: s)
        } else {
            strays.append(i)
        }
    }
    statusMenu?.refresh()
}

// Unplugged mid-gesture: release any held button so macOS is not left with it down.
let removeCallback: IOHIDDeviceCallback = { _, _, _, dev in
    let rid = TouchHID.id(dev)
    strays.removeAll { TouchHID.id($0.ref) == rid }
    if let k = screens.firstIndex(where: { TouchHID.id($0.touch.ref) == rid }) {
        let s = screens[k]
        s.engine.cancel()
        s.cancelQuestions()
        s.interfaces.forEach(closeInterface)
        strays += s.siblings
        screens.remove(at: k)
        print("\(s.name): removed")
        if trustPrompt?.screen === s { closeTrustPrompt() }
        askTrust()
    } else {
        for s in screens { s.siblings.removeAll { TouchHID.id($0.ref) == rid } }
    }
    statusMenu?.refresh()
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let manager = makeManager([[kIOHIDDeviceUsagePageKey: 0x0D, kIOHIDDeviceUsageKey: 0x04]])

func startHID() {
    let r = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    if r != kIOReturnSuccess { print(String(format: "IOHIDManagerOpen failed: 0x%08x", r)) }
    openAll()   // matched while waiting for permission
    askTrust()
    identifyMissing()
    statusMenu?.refresh()
    print("waiting for touchscreens ...")
}

// Apps that seize the touchscreen for themselves, by bundle ID: release it while one runs, take it
// back when it quits or crashes. Retries cover the moment before the kernel frees the device.
//   defaults write local.touchscreen-driver.touchd yieldToApps -array BUNDLE.ID ...
let yieldToApps = (UserDefaults.standard.stringArray(forKey: "yieldToApps") ?? []).filter {
    // Goes into a code requirement below, so only plain bundle IDs.
    $0.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil
}
var yieldedTo: String?
func setYielded(_ y: Bool) {
    yielded = y
    if y {
        screens.forEach { $0.cancelQuestions() }
        closeAll()
        openAll()   // only holds touchscreens still waiting for the trust answer
        print("\(yieldedTo ?? "app") running: touchscreens released")
    } else {
        print("app gone: taking touchscreens back")
        for delay in [0.0, 0.5, 1.5, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                openAll()
                statusMenu?.refresh()
            }
        }
    }
    statusMenu?.refresh()
}

/// Team ID Touch'd is signed with; nil for an unsigned or ad-hoc build.
let ownTeamID: String? = {
    var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
    else { return nil }
    return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
}()

/// Any app can claim a listed bundle ID; only yield to one signed by the same team as Touch'd
/// (checked on the running process). Unsigned builds fall back to the bundle ID.
func mayYield(to a: NSRunningApplication) -> Bool {
    guard let id = a.bundleIdentifier, yieldToApps.contains(id), !a.isTerminated else { return false }
    guard let team = ownTeamID else { return true }
    var code: SecCode?, req: SecRequirement?
    let attrs = [kSecGuestAttributePid: a.processIdentifier] as CFDictionary
    let text = "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
          SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess, let req
    else { return false }
    let ok = SecCodeCheckValidity(code, [], req) == errSecSuccess
    if !ok { print("ignoring app \(a.processIdentifier) claiming to be \(id): signature does not match") }
    return ok
}
func updateYieldedTo() -> Bool {
    let app = yieldToApps.lazy.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:)).first(where: mayYield)
    if let app { yieldedTo = TouchHID.clean(app.localizedName ?? app.bundleIdentifier ?? "app") }
    return app != nil
}
yielded = updateYieldedTo()
for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
    NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { n in
        let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let id = a?.bundleIdentifier, yieldToApps.contains(id) else { return }
        let y = updateYieldedTo()
        if y != yielded { setYielded(y) }
    }
}

// Re-read display layout when displays are added, removed or rearranged.
CGDisplayRegisterReconfigurationCallback({ _, flags, _ in
    guard !flags.contains(.beginConfigurationFlag) else { return }
    DispatchQueue.main.async {
        screens.forEach { $0.refreshBounds() }
        statusMenu?.refresh()
    }
}, nil)

// Stop cleanly (menu Quit, Ctrl-C or kill): end any gesture so no mouse button stays down,
// release the seize.
func stop() -> Never {
    screens.forEach { $0.cancelQuestions() }
    closeAll()
    IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    print("stopped")
    exit(0)
}
var signalSources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { stop() }
    src.resume()
    signalSources.append(src)
}

if !dryRun {
    statusMenu = StatusMenu(status: statusText, isPaused: { paused }, setPaused: setPaused,
                            canIdentify: { active && screens.contains { $0.trust == true } && displayOverride == nil },
                            identify: identifyAll, calibrate: calibrateAll,
                            returnMouse: { cursorReturn.enabled },
                            setReturnMouse: { cursorReturn.enabled = $0; if !$0 { cursorReturn.reset() } },
                            largeButtons: { windowButtons.enabled },
                            setLargeButtons: { windowButtons.enabled = $0 },
                            snapTaps: { tapSnap.enabled }, setSnapTaps: { tapSnap.enabled = $0 },
                            touchscreens: { screens.map { s in
                                ("\(s.name) (\(s.key))", s.trust == true, { [weak s] in
                                    guard let s else { return }
                                    if s.trust == true { setTrust(s, false) } else {
                                        // Ask again rather than trusting on one click.
                                        closeTrustPrompt()
                                        applyTrust(to: [s], nil)
                                    }
                                })
                            } },
                            forgetTrust: forgetTrust,
                            quit: { stop() })
}

// Wait for permissions without quitting: the menu shows what is missing, and Touch'd starts
// by itself once both are granted.
permissionProblem = missingPermission()
if let p = permissionProblem {
    print("\(p): grant it to Touch'd in System Settings > Privacy & Security; waiting ...")
    statusMenu?.refresh()
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
        permissionProblem = missingPermission()
        statusMenu?.refresh()
        if permissionProblem == nil { t.invalidate(); print("permissions granted"); startHID() }
    }
} else {
    startHID()
}
app.run()
