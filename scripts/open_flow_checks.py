#!/usr/bin/env python3
"""Checks for the open-source build (build_open.sh).

  osch-freq TOP.vhd
      Print the OSCH NOM_FREQ of the design. GHDL drops the label attribute
      and the generic map is inside translate_off, so the build sets the
      parameter on the netlist from this value. Fails unless the attribute
      and the (simulation) generic map / component default all agree.

  pins LPF ROUTED.json FINAL.bit TRELLIS_DB PACKAGE
      Check every LOCATE / IOBUF preference of the .lpf against
        (a) nextpnr's placement (routed JSON: bel and IO attributes) and
        (b) the final bitstream, read back with pytrellis: the PIO at the
            package pin (from the Trellis database, not from nextpnr) has
            exactly the configuration bits of the IO type / direction and
            of the pull mode,
      and that no other PIO is configured. Prints a pin report. (Bit level,
      because enum decoding is ambiguous: e.g. PULLMODE NONE shares a bit
      with BASE_TYPE OUTPUT_SSTL25_I, and LVCMOS33 / LVTTL33 / LVCMOS25 have
      the same PIO bits; the bank voltage is set by the board's VCCIO.)

  summary REPORT.json UNPACKED.config FREQ
      Timing (fmax vs the OSCH constraint), utilisation, and the OSCH
      frequency programmed in the decoded bitstream.
"""
import json
import re
import sys


def die(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def osch_freq(path):
    src = re.sub(r"--.*", "", open(path).read())
    attr = re.findall(r'attribute\s+NOM_FREQ\s+of\s+(\w+)\s*:\s*label\s+is\s+"([^"]+)"', src, re.I)
    gens = re.findall(r'NOM_FREQ\s*(?::\s*string\s*:=|=>)\s*"([^"]+)"', src, re.I)
    inst = re.findall(r'(\w+)\s*:\s*OSCH\b', src, re.I)
    if len(inst) != 1:
        die(f"expected one OSCH instance, found {inst}")
    if len(attr) != 1 or attr[0][0].lower() != inst[0].lower():
        die(f"expected one NOM_FREQ attribute on {inst[0]}, found {attr}")
    f = attr[0][1]
    if any(g != f for g in gens):
        die(f"OSCH NOM_FREQ attribute {f} disagrees with generic(s) {gens}")
    print(f)


def parse_lpf(path):
    text = open(path).read()
    text = re.sub(r"(#|//).*", "", text)
    locs, bufs, other = {}, {}, []
    for cmd in text.split(";"):
        w = cmd.split()
        if not w:
            continue
        if w[0] == "LOCATE" and len(w) == 5 and w[1] == "COMP" and w[3] == "SITE":
            locs[w[2].strip('"')] = w[4].strip('"')
        elif w[0] == "IOBUF" and w[1] == "PORT":
            d = bufs.setdefault(w[2].strip('"'), {})
            for kv in w[3:]:
                k, v = kv.split("=", 1)
                d[k] = v
        else:
            other.append(" ".join(w))
    return locs, bufs, other


def pic_tile(row, col, maxrow, maxcol):
    # Trellis MachXO2 PIC tile names: top/bottom PT/PB<col+1>, left/right PL/PR<row>
    if row == 0:
        return f"PT{col + 1}"
    if row == maxrow:
        return f"PB{col + 1}"
    if col == 0:
        return f"PL{row}"
    if col == maxcol:
        return f"PR{row}"
    raise ValueError((row, col))


def load_trellis(dbdir):
    import os
    lib = os.path.join(os.path.dirname(os.path.dirname(dbdir.rstrip("/"))), "..", "lib", "trellis")
    sys.path.insert(0, os.path.normpath(lib))
    import pytrellis
    pytrellis.load_database(dbdir)
    return pytrellis


def bitset(group):
    return {(b.frame, b.bit) for b in group.bits if not b.inv}


def pins(lpf, routed, bitfile, dbdir, package):
    import io
    import contextlib
    locs, bufs, other = parse_lpf(lpf)
    mod = json.load(open(routed))["modules"]["top"]
    ports = {}
    for name, p in mod["ports"].items():
        for i, _ in enumerate(p["bits"]):
            nm = name if len(p["bits"]) == 1 else f"{name}[{i}]"
            ports[nm] = p["direction"]
    ios = {}
    for cname, c in mod["cells"].items():
        if c["type"] == "TRELLIS_IO":
            ios[cname.split("$")[0]] = c
    pt = load_trellis(dbdir)
    chip = pt.Bitstream.read_bit(bitfile).deserialise_chip()
    dev = chip.info.name
    pkg = json.load(open(f"{dbdir}/{chip.info.family}/{dev}/iodb.json"))["packages"][package]
    maxrow = max(v["row"] for v in pkg.values())
    maxcol = max(v["col"] for v in pkg.values())
    tiles = {}
    for tname in chip.tiles.keys():
        short, ttype = tname.split(":")
        if re.match(r"P[TBLR]\d+$", short):
            tiles[short] = chip.tiles[tname]

    def bitdb(tile):
        return pt.get_tile_bitdata(pt.TileLocator(chip.info.family, dev, tile.info.type))

    def enum_bits(db, name):
        e = db.get_data_for_enum(name)
        return e, {(b.frame, b.bit) for k in e.options.keys() for b in e.options[k].bits}

    def domain(tile):
        """all bits of the BASE_TYPE and PULLMODE settings of the tile's PIOs"""
        db = bitdb(tile)
        enums = list(db.get_settings_enums())
        dom = set()
        for pio in ("PIOA", "PIOB", "PIOC", "PIOD"):
            for setting in ("BASE_TYPE", "PULLMODE"):
                if f"{pio}.{setting}" in enums:
                    dom |= enum_bits(db, f"{pio}.{setting}")[1]
        return dom

    errors = []
    used = set()
    expect = {}
    print(f"{'port':<14} {'dir':<7} {'pin':>4}  {'lpf IO_TYPE/PULLMODE':<22} {'nextpnr bel':<16} bitstream (pytrellis)")
    key_sort = lambda s: (re.sub(r"\[\d+\]", "", s), int((re.findall(r"\d+", s) or ["0"])[-1]))
    for port in sorted(ports, key=key_sort):
        d = ports[port]
        if port not in locs:
            errors.append(f"{port}: no LOCATE in the lpf")
            continue
        pin = locs[port]
        want = bufs.get(port, {})
        iot = want.get("IO_TYPE", "LVCMOS33")
        pull = want.get("PULLMODE")
        site = pkg.get(pin)
        if site is None:
            errors.append(f"{port}: pin {pin} not in package {package}")
            continue
        # (a) nextpnr placement and IO attributes
        c = ios.get(port)
        bel = c["attributes"].get("NEXTPNR_BEL", "?") if c else "?"
        exp_bel = f"X{site['col']}/Y{site['row']}/PIO{site['pio']}"
        if bel != exp_bel:
            errors.append(f"{port}: placed at {bel}, pin {pin} is {exp_bel}")
        if c:
            a = c["attributes"]
            for k, v in want.items():
                if a.get(k, "").strip() != v:
                    errors.append(f"{port}: nextpnr attribute {k}={a.get(k)!r}, lpf {v}")
        # (b) final bitstream, bit level
        short = pic_tile(site["row"], site["col"], maxrow, maxcol)
        pio = "PIO" + site["pio"]
        used.add((short, pio))
        tile = tiles.get(short)
        if tile is None:
            errors.append(f"{port}: no tile {short} in the bitstream")
            continue
        db = bitdb(tile)
        e, _ = enum_bits(db, f"{pio}.BASE_TYPE")
        bdir = {"input": "INPUT", "output": "OUTPUT", "inout": "BIDIR"}[d]
        opt = f"{bdir}_{iot}"
        if opt not in list(e.options.keys()):
            errors.append(f"{port}: {short} {pio} has no BASE_TYPE {opt}")
            continue
        res = []
        expect.setdefault(short, set()).update(bitset(e.options[opt]))
        if e.options[opt].match(tile.cram):
            res.append(f"BASE_TYPE={opt}")
        else:
            errors.append(f"{port}: {short} {pio} BASE_TYPE bits are not {opt}")
        if pull is not None:
            pg = enum_bits(db, f"{pio}.PULLMODE")[0].options[pull]
            expect[short].update(bitset(pg))
            if pg.match(tile.cram):
                res.append(f"PULLMODE={pull}")
            else:
                errors.append(f"{port}: {short} {pio} PULLMODE bits are not {pull}")
        print(f"{port:<14} {d:<7} {pin:>4}  {iot + '/' + str(pull):<22} {bel:<16} {short}.{pio} {' '.join(res)}")
        for k in want:
            if k not in ("IO_TYPE", "PULLMODE"):
                errors.append(f"{port}: lpf attribute {k} not checked against the bitstream")

    # exactly these bits: nothing else set in any PIO's BASE_TYPE / PULLMODE
    # (so no other PIO is configured, and no other IO type or pull mode)
    for short, tile in sorted(tiles.items()):
        dom = domain(tile)
        on = {fb for fb in dom if tile.cram.bit(*fb)}
        exp = expect.get(short, set()) & dom
        if on != exp:
            errors.append(f"tile {short}: IO configuration bits set {sorted(on - exp)}, "
                          f"missing {sorted(exp - on)}, beyond the lpf's pins / types / pull modes")
    unused = sorted(set(locs) - set(ports))
    unused_buf = sorted(set(bufs) - set(ports))
    print(f"\nlpf LOCATEs for ports not in the design (ignored, as by Diamond): "
          f"{', '.join(f'{p}@{locs[p]}' for p in unused) or 'none'}")
    if set(unused_buf) - set(unused):
        print(f"lpf IOBUFs for ports not in the design: {', '.join(sorted(set(unused_buf) - set(unused)))}")
    print("other lpf preferences (not read by nextpnr-machxo2): " + ("; ".join(other) or "none"))
    print(f"\n{len(ports)} ports checked, {len(used)} PIOs configured in the bitstream; no other IO configuration bits set")
    if errors:
        for e in errors:
            print("ERROR: " + e)
        die(f"{len(errors)} pin check error(s)")
    print("PASS: every port's pin, IO type/direction and pull mode in the bitstream match the lpf")


def summary(report, config, freq):
    r = json.load(open(report))
    ok = True
    for clk, f in r["fmax"].items():
        slack = 1000 / f["constraint"] - 1000 / f["achieved"]
        print(f"timing {clk}: fmax {f['achieved']:.2f} MHz, constraint {f['constraint']:.2f} MHz "
              f"(period {1000 / f['constraint']:.2f} ns, slack {slack:.2f} ns)")
        if abs(f["constraint"] - float(freq)) > 0.01 or f["achieved"] < f["constraint"]:
            ok = False
    if not r["fmax"]:
        print("timing: no clock found")
        ok = False
    print("utilisation:")
    for k, u in r["utilization"].items():
        if u["used"]:
            print(f"  {k:<14} {u['used']:>5} / {u['available']:<5} {100 * u['used'] / u['available']:5.1f} %")
    cfg = open(config).read()
    m = re.search(r"enum: OSCH\.NOM_FREQ (\S+)", cfg)
    print(f"bitstream OSCH.NOM_FREQ = {m.group(1) if m else 'not set (2.08 MHz default)'} (wanted {freq})")
    if not m or m.group(1) != freq:
        ok = False
    if not ok:
        die("timing / OSCH frequency check")
    print("PASS: timing met at the OSCH frequency, OSCH programmed to it")


if __name__ == "__main__":
    cmd, args = sys.argv[1], sys.argv[2:]
    {"osch-freq": osch_freq, "pins": pins, "summary": summary}[cmd](*args)
