// SPDX-License-Identifier: GPL-2.0-or-later
// hidlog: log raw and decoded touch reports from a HID touchscreen.
// Opens the device non-exclusively (macOS keeps handling it as usual).
// Usage: hidlog [vid pid]   (default 0x222A 0x0001, ILITEK-TP)
// Needs Input Monitoring permission for the terminal app.
#include <IOKit/hid/IOHIDManager.h>
#include <IOKit/hidsystem/IOHIDLib.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach_time.h>

#define MAX_SLOTS 16

typedef struct { int tip, id, x, y, seen; } Slot;

static Slot slots[MAX_SLOTS];
static CFMutableDictionaryRef slotOfCollection; // collection cookie -> slot index
static int nextSlot;
static long scanTime = -1;
static uint64_t t0;
static mach_timebase_info_data_t tb;

static double now_ms(void) {
    return (double)(mach_absolute_time() - t0) * tb.numer / tb.denom / 1e6;
}

static int slot_for(IOHIDElementRef el) {
    IOHIDElementRef parent = IOHIDElementGetParent(el);
    if (!parent) return -1;
    if (IOHIDElementGetUsagePage(parent) != 0x0D || IOHIDElementGetUsage(parent) != 0x22)
        return -1; // not a Finger collection
    uintptr_t key = (uintptr_t)IOHIDElementGetCookie(parent);
    const void *v;
    if (CFDictionaryGetValueIfPresent(slotOfCollection, (const void *)key, &v))
        return (int)(intptr_t)v;
    if (nextSlot >= MAX_SLOTS) return -1;
    int s = nextSlot++;
    CFDictionarySetValue(slotOfCollection, (const void *)key, (const void *)(intptr_t)s);
    return s;
}

static void flush(long contactCount) {
    printf("%10.1f ms  scan=%-8ld count=%-3ld |", now_ms(), scanTime, contactCount);
    for (int i = 0; i < nextSlot; i++) {
        if (!slots[i].seen) continue;
        printf(" [%d] tip=%d id=%-2d x=%-5d y=%-5d |", i, slots[i].tip, slots[i].id,
               slots[i].x, slots[i].y);
        slots[i].seen = 0;
    }
    printf("\n");
    fflush(stdout);
}

static void on_value(void *ctx, IOReturn r, void *sender, IOHIDValueRef value) {
    (void)ctx; (void)r; (void)sender;
    IOHIDElementRef el = IOHIDValueGetElement(value);
    uint32_t page = IOHIDElementGetUsagePage(el), usage = IOHIDElementGetUsage(el);
    long v = IOHIDValueGetIntegerValue(value);

    if (page == 0x0D && usage == 0x56) { scanTime = v; return; }      // Scan Time
    if (page == 0x0D && usage == 0x54) { flush(v); return; }          // Contact Count: end of report

    int s = slot_for(el);
    if (s < 0) return;
    slots[s].seen = 1;
    if (page == 0x0D && usage == 0x42) slots[s].tip = (int)v;         // Tip Switch
    else if (page == 0x0D && usage == 0x51) slots[s].id = (int)v;     // Contact ID
    else if (page == 0x01 && usage == 0x30) slots[s].x = (int)v;      // X
    else if (page == 0x01 && usage == 0x31) slots[s].y = (int)v;      // Y
}

static void on_report(void *ctx, IOReturn r, void *sender, IOHIDReportType type,
                      uint32_t reportID, uint8_t *report, CFIndex len) {
    (void)r; (void)sender; (void)type;
    int tag = (int)(intptr_t)ctx;
    printf("%10.1f ms  RAW if=%02x/%02x id=%u len=%ld:", now_ms(), tag >> 16, tag & 0xFFFF,
           reportID, (long)len);
    for (CFIndex i = 0; i < len; i++) printf(" %02x", report[i]);
    printf("\n");
}


static void on_match(void *ctx, IOReturn r, void *sender, IOHIDDeviceRef dev) {
    (void)ctx; (void)r; (void)sender;
    CFStringRef name = IOHIDDeviceGetProperty(dev, CFSTR(kIOHIDProductKey));
    CFNumberRef page = IOHIDDeviceGetProperty(dev, CFSTR(kIOHIDPrimaryUsagePageKey));
    CFNumberRef usage = IOHIDDeviceGetProperty(dev, CFSTR(kIOHIDPrimaryUsageKey));
    int p = 0, u = 0;
    if (page) CFNumberGetValue(page, kCFNumberIntType, &p);
    if (usage) CFNumberGetValue(usage, kCFNumberIntType, &u);
    char buf[128] = "?";
    if (name) CFStringGetCString(name, buf, sizeof buf, kCFStringEncodingUTF8);
    printf("matched: %s  primary usage 0x%02x/0x%02x\n", buf, p, u);

    // List feature elements (where mode switches such as Input Mode 0x0D/0x52 live).
    CFArrayRef els = IOHIDDeviceCopyMatchingElements(dev, NULL, kIOHIDOptionsTypeNone);
    for (CFIndex i = 0; els && i < CFArrayGetCount(els); i++) {
        IOHIDElementRef el = (IOHIDElementRef)CFArrayGetValueAtIndex(els, i);
        if (IOHIDElementGetType(el) != kIOHIDElementTypeFeature) continue;
        IOHIDElementRef par = IOHIDElementGetParent(el);
        long cur = -1;
        IOHIDValueRef val = NULL;
        if (IOHIDDeviceGetValue(dev, el, &val) == kIOReturnSuccess && val)
            cur = IOHIDValueGetIntegerValue(val);
        printf("  feature: usage 0x%02x/0x%02x  in 0x%02x/0x%02x  report %u  bits %u  "
               "range %ld..%ld  value %ld\n",
               IOHIDElementGetUsagePage(el), IOHIDElementGetUsage(el),
               par ? IOHIDElementGetUsagePage(par) : 0, par ? IOHIDElementGetUsage(par) : 0,
               IOHIDElementGetReportID(el), IOHIDElementGetReportSize(el),
               IOHIDElementGetLogicalMin(el), IOHIDElementGetLogicalMax(el), cur);
    }
    if (els) CFRelease(els);

    // Raw reports from every interface, tagged with its primary usage.
    uint8_t *rb = calloc(1, 512);
    IOHIDDeviceRegisterInputReportCallback(dev, rb, 512, on_report,
                                           (void *)(intptr_t)((p << 16) | u));
    if (p != 0x0D) { printf("  (non-digitizer interface: raw reports only)\n"); return; }
    IOHIDDeviceRegisterInputValueCallback(dev, on_value, NULL);
    printf("logging. Touch the screen. Ctrl-C to stop.\n");
}

int main(int argc, char **argv) {
    int vid = 0x222A, pid = 0x0001;
    if (argc == 3) { vid = (int)strtol(argv[1], NULL, 0); pid = (int)strtol(argv[2], NULL, 0); }
    setvbuf(stdout, NULL, _IOLBF, 0); // line-buffered: nothing lost on Ctrl-C when piped
    mach_timebase_info(&tb);
    t0 = mach_absolute_time();
    slotOfCollection = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);

    IOHIDManagerRef mgr = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    CFNumberRef v = CFNumberCreate(NULL, kCFNumberIntType, &vid);
    CFNumberRef p = CFNumberCreate(NULL, kCFNumberIntType, &pid);
    const void *keys[] = { CFSTR(kIOHIDVendorIDKey), CFSTR(kIOHIDProductIDKey) };
    const void *vals[] = { v, p };
    CFDictionaryRef match = CFDictionaryCreate(NULL, keys, vals, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOHIDManagerSetDeviceMatching(mgr, match);
    IOHIDManagerRegisterDeviceMatchingCallback(mgr, on_match, NULL);
    IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);

    // Ask for Input Monitoring. This adds the hosting app to the list in
    // System Settings > Privacy & Security > Input Monitoring.
    if (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted &&
        !IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)) {
        fprintf(stderr, "Input Monitoring not granted. Turn it on for the app running this "
                        "command (System Settings > Privacy & Security > Input Monitoring), "
                        "quit and reopen that app, then retry.\n");
        return 1;
    }

    IOReturn r = IOHIDManagerOpen(mgr, kIOHIDOptionsTypeNone);
    if (r != kIOReturnSuccess) {
        fprintf(stderr, "IOHIDManagerOpen failed: 0x%08x. Grant Input Monitoring to this "
                        "terminal app (System Settings > Privacy & Security), then retry.\n", r);
        return 1;
    }
    printf("waiting for device %04X:%04X ...\n", vid, pid);
    CFRunLoopRun();
    return 0;
}
