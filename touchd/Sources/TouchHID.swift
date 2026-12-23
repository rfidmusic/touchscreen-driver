// SPDX-License-Identifier: GPL-2.0-or-later
// Generic HID touchscreen support, shared by Touch'd and touchviz.
//
// Any touchscreen that follows the HID digitizer spec (the "HID-compliant touch screen"
// Windows uses) describes its own report format in its report descriptor. TouchLayout reads
// that descriptor: which report carries the fingers, and where each finger's Tip Switch,
// Contact ID, X and Y sit, plus Contact Count and Scan Time. TouchDecoder then turns raw input
// reports into frames, including "hybrid" devices that split one frame over several reports.
//
// Many panels boot in a single-touch mouse mode and only start multitouch after the host does
// what Windows does at connect: read the Contact Count Maximum feature and the certification
// blob, and set Device Mode to multi-input. requestMultitouch does the same.
//
// DisplayMap remembers which display each touchscreen controls (set by Touch'd's
// tap-to-identify); other apps that read the touchscreen may use the same setting.

import CoreGraphics
import CryptoKit
import Foundation
import IOKit.hid

struct Contact: Equatable {
    var id: Int
    var tip: Bool
    var x: Double   // normalized 0...1
    var y: Double   // normalized 0...1
}

struct TouchFrame {
    var contacts: [Contact]   // only contacts the device reported in this frame
    var scanTime: UInt32
}

// MARK: report descriptor

struct HIDField {
    var reportID: UInt8
    var bitOffset: Int   // from the start of the report, after the report ID byte (if any)
    var bitSize: Int
    var logicalMin: Int
    var logicalMax: Int

    func raw(_ b: UnsafeBufferPointer<UInt8>, idByte: Int) -> Int? {
        let start = bitOffset + idByte * 8
        guard bitSize > 0, bitSize <= 32, (start + bitSize + 7) / 8 <= b.count else { return nil }
        var v = 0
        for k in 0..<bitSize {
            let bit = start + k
            if b[bit >> 3] & (1 << UInt8(bit & 7)) != 0 { v |= 1 << k }
        }
        if logicalMin < 0 && bitSize < 64 && v & (1 << (bitSize - 1)) != 0 { v -= 1 << bitSize }
        return v
    }

    func normalized(_ b: UnsafeBufferPointer<UInt8>, idByte: Int) -> Double? {
        guard let v = raw(b, idByte: idByte), logicalMax > logicalMin else { return nil }
        return min(max(Double(v - logicalMin) / Double(logicalMax - logicalMin), 0), 1)
    }
}

struct TouchLayout {
    struct Finger {
        var tip: HIDField?
        var id: HIDField?
        var confidence: HIDField?
        var x: HIDField
        var y: HIDField
    }

    var usesReportIDs = false
    var reportID: UInt8 = 0
    var fingers: [Finger] = []
    var contactCount: HIDField?
    var scanTime: HIDField?
    /// Feature reports Windows reads at connect (Contact Count Maximum, certification blob).
    var probeFeatures: [UInt8] = []
    /// Device Mode feature (0 mouse, 2 multi-input) and its report's length in bytes.
    var deviceMode: HIDField?
    var featureLengths: [UInt8: Int] = [:]

    /// Largest report accepted, in bits: the HID limit of 65535 bytes. A descriptor that claims
    /// more (or overflows) is from a broken or hostile device and is rejected.
    static let maxReportBits = 65535 * 8
    /// Most contacts one frame may claim (hybrid devices); real panels report 10 or so.
    static let maxContacts = 64

    /// Parses a report descriptor; nil when it has no touch screen collection with X and Y.
    init?(descriptor d: [UInt8]) {
        struct Globals {
            var page = 0, logMin = 0, logMax = 0, size = 0, count = 0, reportID: UInt8 = 0
        }
        enum Kind { case input, feature, output }
        var g = Globals()
        var stack: [Globals] = []
        var usages: [(page: Int, id: Int)] = []
        var usageMin: (page: Int, id: Int)?
        var offsets: [String: Int] = [:]   // "kind/reportID" -> bits used so far
        // Collection stack: (usage page, usage, finger index or -1)
        var collections: [(page: Int, usage: Int, finger: Int)] = []
        var fingerParts: [Int: (tip: HIDField?, id: HIDField?, conf: HIDField?, x: HIDField?, y: HIDField?)] = [:]
        var nextFinger = 0
        var looseX: HIDField?, looseY: HIDField?, looseTip: HIDField?
        var fingerReport: UInt8?

        func signed(_ v: UInt32, _ n: Int) -> Int {
            switch n {
            case 1: return Int(Int8(truncatingIfNeeded: v))
            case 2: return Int(Int16(truncatingIfNeeded: v))
            case 4: return Int(Int32(truncatingIfNeeded: v))
            default: return 0
            }
        }

        var i = 0
        while i < d.count {
            let prefix = d[i]
            if prefix == 0xFE {   // long item: skip
                guard i + 2 < d.count else { break }
                i += 3 + Int(d[i + 1]); continue
            }
            let n = [0, 1, 2, 4][Int(prefix & 3)]
            guard i + n < d.count else { break }
            var v: UInt32 = 0
            for k in 0..<n { v |= UInt32(d[i + 1 + k]) << (8 * k) }
            let type = (prefix >> 2) & 3, tag = prefix >> 4
            i += 1 + n

            switch type {
            case 1:   // global
                switch tag {
                case 0: g.page = Int(v)
                case 1: g.logMin = signed(v, n)
                case 2:
                    g.logMax = signed(v, n)
                    if g.logMax < g.logMin { g.logMax = Int(v) }   // unsigned maximum
                case 7: g.size = Int(v)
                case 8: g.reportID = UInt8(truncatingIfNeeded: v); usesReportIDs = true
                case 9: g.count = Int(v)
                case 10: stack.append(g)
                case 11: if let s = stack.popLast() { g = s }
                default: break
                }
            case 2:   // local
                let u = n == 4 ? (page: Int(v >> 16), id: Int(v & 0xFFFF)) : (page: g.page, id: Int(v))
                switch tag {
                case 0: usages.append(u)
                case 1: usageMin = u
                case 2:
                    if let lo = usageMin, u.id >= lo.id, u.id - lo.id < 256 {
                        usages += (lo.id...u.id).map { (page: lo.page, id: $0) }
                    }
                    usageMin = nil
                default: break
                }
            case 0:   // main
                switch tag {
                case 0xA:   // collection
                    let u = usages.first ?? (page: 0, id: 0)
                    var finger = collections.last?.finger ?? -1
                    if v == 2 && u.page == 0x0D && u.id == 0x22 { finger = nextFinger; nextFinger += 1 }
                    collections.append((u.page, u.id, finger))
                case 0xC:
                    _ = collections.popLast()
                case 8, 9, 0xB:
                    let kind: Kind = tag == 8 ? .input : tag == 9 ? .output : .feature
                    let key = "\(kind)/\(g.reportID)"
                    let base = offsets[key] ?? 0
                    let bits = g.size.multipliedReportingOverflow(by: g.count)
                    guard g.size >= 0, g.count >= 0, !bits.overflow,
                          bits.partialValue <= Self.maxReportBits - base else { return nil }
                    offsets[key] = base + bits.partialValue
                    if kind == .feature { featureLengths[g.reportID] = (base + bits.partialValue + 7) / 8 }
                    let constant = v & 1 != 0, variable = v & 2 != 0
                    if !constant && variable {
                        let inTouch = collections.contains { $0.page == 0x0D && $0.usage == 0x04 }
                        let finger = collections.last?.finger ?? -1
                        // Items past the last usage all take the last usage, and the last one wins,
                        // so only the first usages.count - 1 items and the final item matter.
                        let items = g.count <= usages.count ? Array(0..<g.count)
                            : Array(0..<max(usages.count - 1, 0)) + (usages.isEmpty ? [] : [g.count - 1])
                        for k in items {
                            let u = usages[min(k, usages.count - 1)]
                            let f = HIDField(reportID: g.reportID, bitOffset: base + k * g.size, bitSize: g.size,
                                             logicalMin: g.logMin, logicalMax: g.logMax)
                            switch (kind, u.page, u.id) {
                            case (.feature, 0x0D, 0x55), (.feature, 0xFF00, 0xC5):
                                if !probeFeatures.contains(g.reportID) { probeFeatures.append(g.reportID) }
                            case (.feature, 0x0D, 0x52):
                                deviceMode = f
                            case (.input, _, _) where inTouch:
                                if finger >= 0 {
                                    var p = fingerParts[finger] ?? (nil, nil, nil, nil, nil)
                                    switch (u.page, u.id) {
                                    case (0x0D, 0x42): p.tip = f
                                    case (0x0D, 0x51): p.id = f
                                    case (0x0D, 0x47): p.conf = f
                                    case (0x01, 0x30): p.x = f
                                    case (0x01, 0x31): p.y = f
                                    default: break
                                    }
                                    fingerParts[finger] = p
                                    if fingerReport == nil { fingerReport = g.reportID }
                                } else {
                                    switch (u.page, u.id) {
                                    case (0x0D, 0x54): contactCount = f
                                    case (0x0D, 0x56): scanTime = f
                                    case (0x0D, 0x42): looseTip = f
                                    case (0x01, 0x30): looseX = f; if fingerReport == nil { fingerReport = g.reportID }
                                    case (0x01, 0x31): looseY = f
                                    default: break
                                    }
                                }
                            default: break
                            }
                        }
                    }
                default: break
                }
                usages = []; usageMin = nil
            default: break
            }
        }

        fingers = fingerParts.keys.sorted().compactMap { k in
            let p = fingerParts[k]!
            guard let x = p.x, let y = p.y else { return nil }
            return Finger(tip: p.tip, id: p.id, confidence: p.conf, x: x, y: y)
        }
        if fingers.isEmpty, let x = looseX, let y = looseY {   // single-touch screen: no finger collections
            fingers = [Finger(tip: looseTip, id: nil, confidence: nil, x: x, y: y)]
        }
        guard !fingers.isEmpty, let r = fingerReport else { return nil }
        reportID = r
        // Count and scan time only count if they travel in the finger report.
        if contactCount?.reportID != r { contactCount = nil }
        if scanTime?.reportID != r { scanTime = nil }
    }
}

// MARK: decoding

/// Turns input reports into frames. Keeps state for hybrid devices, whose first report of a
/// frame carries the total contact count and later reports carry the rest (count 0).
final class TouchDecoder {
    let layout: TouchLayout
    private var pending: [Contact] = []
    private var expected = 0

    init(_ layout: TouchLayout) { self.layout = layout }

    func feed(_ b: UnsafeBufferPointer<UInt8>) -> TouchFrame? {
        let L = layout
        let idByte = L.usesReportIDs ? 1 : 0
        if L.usesReportIDs { guard b.count > 0, b[0] == L.reportID else { return nil } }

        var slots = L.fingers.count
        if let cf = L.contactCount, let c = cf.raw(b, idByte: idByte) {
            if c > 0 { pending = []; expected = min(c, TouchLayout.maxContacts) }
            slots = min(max(expected - pending.count, 0), L.fingers.count)
        }
        var got: [Contact] = []
        for (k, f) in L.fingers.prefix(slots).enumerated() {
            guard let x = f.x.normalized(b, idByte: idByte), let y = f.y.normalized(b, idByte: idByte) else { continue }
            let tip = f.tip.flatMap { $0.raw(b, idByte: idByte) }.map { $0 != 0 } ?? true
            if let c = f.confidence?.raw(b, idByte: idByte), c == 0, tip { continue }   // palm
            let id = f.id.flatMap { $0.raw(b, idByte: idByte) } ?? k
            got.append(Contact(id: id, tip: tip, x: x, y: y))
        }
        let scan = UInt32(truncatingIfNeeded: L.scanTime.flatMap { $0.raw(b, idByte: idByte) } ?? 0)

        guard L.contactCount != nil else {
            // No count: every slot is sent each time; lifted or unused slots have tip off.
            return TouchFrame(contacts: got, scanTime: scan)
        }
        pending += got
        guard pending.count >= expected else { return nil }   // rest of the frame comes next
        defer { pending = []; expected = 0 }
        return TouchFrame(contacts: pending, scanTime: scan)
    }
}

// MARK: devices

enum TouchHID {
    static func int(_ dev: IOHIDDevice, _ key: String) -> Int {
        IOHIDDeviceGetProperty(dev, key as CFString) as? Int ?? 0
    }
    static func string(_ dev: IOHIDDevice, _ key: String) -> String {
        clean(IOHIDDeviceGetProperty(dev, key as CFString) as? String ?? "")
    }

    /// Registry entry ID: the same for every IOHIDDevice object made for one interface.
    static func id(_ dev: IOHIDDevice) -> UInt64 {
        var v: UInt64 = 0
        IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(dev), &v)
        return v
    }

    /// The touch layout of an interface, or nil when it is not a touch screen.
    static func layout(_ dev: IOHIDDevice) -> TouchLayout? {
        guard let data = IOHIDDeviceGetProperty(dev, kIOHIDReportDescriptorKey as CFString) as? Data else { return nil }
        return TouchLayout(descriptor: [UInt8](data))
    }

    /// Stable name for a touchscreen across reconnects: vendor:product, plus serial if it has one.
    static func key(_ dev: IOHIDDevice) -> String {
        let s = String(format: "%04X:%04X", int(dev, kIOHIDVendorIDKey), int(dev, kIOHIDProductIDKey))
        let serial = string(dev, kIOHIDSerialNumberKey).trimmingCharacters(in: .whitespaces)
        return serial.isEmpty ? s : s + ":" + serial
    }

    static func name(_ dev: IOHIDDevice) -> String {
        let p = string(dev, kIOHIDProductKey)
        return p.isEmpty ? key(dev) : p
    }

    /// Device strings are untrusted: drop control/format characters (terminal escapes, bidi
    /// overrides) and cap the length before they reach the log, menu or overlay.
    static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter {
            !$0.properties.generalCategory.isControlOrFormat
        }).prefix(64))
    }

    /// True for interfaces that move the pointer (mouse, pointer or digitizer) in any of their
    /// top-level collections, not just the primary one, which the device chooses. Only these are
    /// seized alongside a touchscreen; keyboard, media-key and vendor interfaces stay with macOS.
    static func isPointer(_ dev: IOHIDDevice) -> Bool {
        let pairs = IOHIDDeviceGetProperty(dev, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Int]] ?? []
        return isPointer(usages: pairs.map { ($0[kIOHIDDeviceUsagePageKey] ?? 0, $0[kIOHIDDeviceUsageKey] ?? 0) }
            + [(int(dev, kIOHIDPrimaryUsagePageKey), int(dev, kIOHIDPrimaryUsageKey))])
    }
    static func isPointer(usages: [(page: Int, usage: Int)]) -> Bool {
        usages.contains { $0.page == 0x0D || ($0.page == 0x01 && ($0.usage == 0x01 || $0.usage == 0x02)) }
    }

    /// True when two interfaces belong to the same physical device (e.g. a touchscreen's mouse
    /// fallback interface), so both get seized together.
    static func sameDevice(_ a: IOHIDDevice, _ b: IOHIDDevice) -> Bool {
        let la = int(a, kIOHIDLocationIDKey)
        return la != 0 && la == int(b, kIOHIDLocationIDKey)
            && int(a, kIOHIDVendorIDKey) == int(b, kIOHIDVendorIDKey)
            && int(a, kIOHIDProductIDKey) == int(b, kIOHIDProductIDKey)
    }

    /// Switch the panel to multitouch the way Windows does at connect: read Contact Count
    /// Maximum and the certification blob, then set Device Mode to multi-input (2).
    /// dryRun: only read the features (as any HID host may); do not change the device's mode.
    static func requestMultitouch(_ dev: IOHIDDevice, _ L: TouchLayout, log: Bool, dryRun: Bool = false) {
        var buf = [UInt8](repeating: 0, count: 1024)
        for id in L.probeFeatures {
            var len = CFIndex(buf.count)
            buf[0] = id
            let r = IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, CFIndex(id), &buf, &len)
            if log { print(String(format: "feature report %d: %@ (0x%08x)", id, r == kIOReturnSuccess ? "read" : "FAILED", r)) }
        }
        guard let m = L.deviceMode, let n = L.featureLengths[m.reportID], m.bitSize <= 32 else { return }
        if dryRun { if log { print("dry run: device mode left unchanged") }; return }
        let idByte = L.usesReportIDs ? 1 : 0
        var rep = [UInt8](repeating: 0, count: n + idByte)
        var len = CFIndex(rep.count)
        if IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, CFIndex(m.reportID), &rep, &len) != kIOReturnSuccess {
            rep = [UInt8](repeating: 0, count: n + idByte)
        }
        if L.usesReportIDs { rep[0] = m.reportID }
        for k in 0..<m.bitSize {   // write the value 2
            let bit = m.bitOffset + idByte * 8 + k
            if (2 >> k) & 1 != 0 { rep[bit >> 3] |= 1 << UInt8(bit & 7) } else { rep[bit >> 3] &= ~(1 << UInt8(bit & 7)) }
        }
        let r = IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, CFIndex(m.reportID), rep, rep.count)
        if log { print(String(format: "device mode -> multi-input: %@ (0x%08x)", r == kIOReturnSuccess ? "set" : "FAILED", r)) }
    }
}

// MARK: display mapping

/// Which display each touchscreen controls, saved in Touch'd's preferences.
enum DisplayMap {
    static let suite = "local.touchscreen-driver.touchd"
    fileprivate static var defaults: UserDefaults {
        Bundle.main.bundleIdentifier == suite ? .standard : UserDefaults(suiteName: suite) ?? .standard
    }

    /// Identity of a display that survives reconnects and rearranging: vendor:model:serial.
    static func key(_ id: CGDirectDisplayID) -> String {
        "\(CGDisplayVendorNumber(id)):\(CGDisplayModelNumber(id)):\(CGDisplaySerialNumber(id))"
    }
    /// Saved form: the key plus the display's position, which tells apart identical monitors
    /// that report the same serial.
    static func savedForm(_ id: CGDirectDisplayID) -> String {
        let b = CGDisplayBounds(id)
        return key(id) + "@\(Int(b.minX)),\(Int(b.minY))"
    }
    /// The connected display a saved form names: same identity, and if several, same position.
    static func resolve(_ saved: String) -> CGDirectDisplayID? {
        let k = String(saved.split(separator: "@").first ?? "")
        let matches = onlineDisplays().filter { key($0) == k }
        return matches.first { savedForm($0) == saved } ?? matches.first
    }

    static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &n)
        return Array(ids.prefix(Int(n))).filter { CGDisplayIsInMirrorSet($0) == 0 || CGDisplayIsMain($0) != 0 }
    }

    static func saved(_ touch: String) -> String? {
        (defaults.dictionary(forKey: "displays") as? [String: String])?[touch]
    }

    /// The display saved for this touchscreen, if it is connected.
    static func display(for touch: String) -> CGDirectDisplayID? {
        saved(touch).flatMap(resolve)
    }

    /// Any connected display a touchscreen was set to (before the touchscreen itself is seen).
    static func anyDisplay() -> CGDirectDisplayID? {
        (defaults.dictionary(forKey: "displays") as? [String: String] ?? [:]).values.lazy.compactMap(resolve).first
    }

    static func set(_ touch: String, _ display: CGDirectDisplayID) {
        var m = defaults.dictionary(forKey: "displays") as? [String: String] ?? [:]
        m[touch] = savedForm(display)
        defaults.set(m, forKey: "displays")
        defaults.synchronize()
    }
}

// MARK: trust

/// Which touchscreens the user trusts, saved in Touch'd's preferences. Touch'd asks
/// (Trust.swift). A device is recognised by everything it says about itself: IDs, serial,
/// name and report descriptor. An exact clone of a trusted touchscreen is trusted too: USB has
/// nothing that proves a device's identity.
enum TouchTrust {
    private static let setting = "touchscreenTrust"

    static func fingerprint(_ dev: IOHIDDevice) -> String {
        func raw(_ k: String) -> String { IOHIDDeviceGetProperty(dev, k as CFString) as? String ?? "" }
        return fingerprint(vendor: TouchHID.int(dev, kIOHIDVendorIDKey), product: TouchHID.int(dev, kIOHIDProductIDKey),
                           serial: raw(kIOHIDSerialNumberKey), name: raw(kIOHIDProductKey),
                           descriptor: IOHIDDeviceGetProperty(dev, kIOHIDReportDescriptorKey as CFString) as? Data ?? Data())
    }
    static func fingerprint(vendor: Int, product: Int, serial: String, name: String, descriptor: Data) -> String {
        var h = SHA256()
        for part in [Data("\(vendor):\(product)".utf8), Data(serial.utf8), Data(name.utf8), descriptor] {
            h.update(data: Data("\(part.count):".utf8))   // lengths keep the parts apart
            h.update(data: part)
        }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// true trusted, false refused, nil not asked yet.
    static func decision(_ fingerprint: String) -> Bool? {
        DisplayMap.defaults.dictionary(forKey: setting)?[fingerprint] as? Bool
    }
    static func set(_ fingerprint: String, _ trusted: Bool) {
        var m = DisplayMap.defaults.dictionary(forKey: setting) ?? [:]
        m[fingerprint] = trusted
        DisplayMap.defaults.set(m, forKey: setting)
    }
    static func forgetAll() { DisplayMap.defaults.removeObject(forKey: setting) }
}

private extension Unicode.GeneralCategory {
    var isControlOrFormat: Bool {
        switch self {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned: return true
        default: return false
        }
    }
}
