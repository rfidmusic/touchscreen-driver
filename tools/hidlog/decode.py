#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Decode ILITEK 222A:0001 report ID 4 lines from hidlog output.

Layout found from captures (64 bytes):
  [0]        report ID (4)
  [1+5*i]    slot i: bits 0-5 contact ID, bit 6 tip switch   (i = 0..9)
  [2+5*i]    X, 16-bit little endian, 0..16384
  [4+5*i]    Y, 16-bit little endian, 0..16384
  [51..54]   scan time, 32-bit LE (100 us units)
  [55]       contact count in this report
"""
import re
import sys

RAW = re.compile(r"^\s*([\d.]+) ms\s+RAW(?: if=\S+)? id=4 len=64:((?: [0-9a-f]{2})+)")


def decode(b):
    slots = []
    for i in range(10):
        o = 1 + 5 * i
        flags = b[o]
        slots.append({
            "tip": (flags >> 6) & 1,
            "id": flags & 0x3F,
            "x": b[o + 1] | b[o + 2] << 8,
            "y": b[o + 3] | b[o + 4] << 8,
        })
    scan = int.from_bytes(bytes(b[51:55]), "little")
    return slots, scan, b[55]


def main(path):
    prev_ids = set()
    max_count = 0
    lifts_explicit = lifts_dropped = 0
    reports = 0
    for line in open(path):
        m = RAW.match(line)
        if not m:
            continue
        b = [int(x, 16) for x in m.group(2).split()]
        slots, scan, count = decode(b)
        reports += 1
        max_count = max(max_count, count)
        live = slots[:count]
        down = {s["id"] for s in live if s["tip"]}
        up = {s["id"] for s in live if not s["tip"]}
        gone = prev_ids - down - up            # vanished with no tip=0 report
        lifts_explicit += len(up & prev_ids)
        lifts_dropped += len(gone)
        if up or gone or down != prev_ids:
            desc = " ".join(f"{s['id']}{'v' if s['tip'] else '^'}({s['x']},{s['y']})" for s in live)
            extra = f"  VANISHED={sorted(gone)}" if gone else ""
            print(f"{m.group(1):>10} scan={scan:<8} n={count:<2} {desc}{extra}")
        prev_ids = down
    print(f"\nreports={reports} max_contacts={max_count} "
          f"explicit_lifts={lifts_explicit} vanished_without_lift={lifts_dropped}")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "hidlog.txt")
