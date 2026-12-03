#!/usr/bin/env python3
"""Compare the output traces of the RTL (tests/tb_type3_uart.vhd, TRACE) and
of the gate-level netlist (tests/gl_sim.cc): the outputs must be identical
at every change up to the end of the shorter trace. Columns: KIO10,
SCAN_OUT(9:0), LED_CAPS, LED_SHIFT, then the 12 RGB LED outputs. The RGB
LEDs are compared from one LED PWM period (256 MK-I cycles, 21-23 us; 25 us
here) after the RTL's "# control frame defined" marker: until then they come
from flip-flops without an initial value in the RTL (the netlist and the
hardware start them at 0).

usage: compare_traces.py RTL_TRACE GL_TRACE"""
import sys


def load(path):
    tr, marker = [], None
    for line in open(path):
        if line.startswith("# control frame defined at"):
            marker = int(line.split()[-2])
            continue
        t, unit, v = line.split()
        assert unit == "fs"
        tr.append((int(t), v))
    return tr, marker


def main(rtl_path, gl_path):
    rtl, marker = load(rtl_path)
    gl, _ = load(gl_path)
    if marker is None:
        sys.exit("FAIL: no control frame in the RTL trace")
    end = min(rtl[-1][0], gl[-1][0])
    led_from = marker + 25_000_000_000
    times = sorted({t for t, _ in rtl + gl if t < end})
    ri = gi = 0
    rv, gv = rtl[0][1], gl[0][1]
    bad = []
    for t in times:
        while ri < len(rtl) and rtl[ri][0] <= t:
            rv = rtl[ri][1]
            ri += 1
        while gi < len(gl) and gl[gi][0] <= t:
            gv = gl[gi][1]
            gi += 1
        n = len(rv) if t >= led_from else 13
        if rv[:n] != gv[:n]:
            bad.append((t, rv, gv))
    if bad:
        for b in bad[:5]:
            print("differs at %d fs: RTL %s netlist %s" % b)
        sys.exit("FAIL: %d differences" % len(bad))
    print("gate level == RTL: %d output changes identical up to %.1f us "
          "(RGB LEDs from %.1f us, after the first control frame)" % (len(times), end / 1e9, led_from / 1e9))


if __name__ == "__main__":
    main(*sys.argv[1:])
