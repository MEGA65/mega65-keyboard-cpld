#!/usr/bin/env python3
"""Convert a compressed MachXO2 .bit (ecppack --compress) to a JEDEC file
for programming the internal configuration flash (Diamond Programmer
"FLASH Erase,Program,Verify", openFPGALoader -f, ...).

The MachXO2 configuration flash (CFM) holds the compressed bitstream itself,
from the preamble (FF FF BD B3) on, as 128-bit pages: JEDEC row n = bytes
16n..16n+15 of the bitstream, each byte written MSB first (the layout of
Diamond's MachXO2 JEDEC files, and what openFPGALoader writes to the flash
for a .bit). The rest of the fuse map (rest of the CFM and the UFM) is
zero, as Diamond writes it. The feature row is Diamond's default for a
design without SYSCONFIG preferences (JTAG port on, slave SPI, I2C and
master SPI off, PROGRAMN as GPIO) unless --feabits is given.

Usage: bit2jed.py in.bit out.jed --device LCMXO2-1200HC-5TG100C [--design name]
"""
import argparse
import datetime
import sys

# total fuses (CFM + UFM pages x 128) and CFM pages, from the MachXO2
# family data sheet / Diamond's JEDEC files (QF value)
DEVICES = {
    "LCMXO2-256":  (575 + 0) * 128,
    "LCMXO2-640":  (1151 + 191) * 128,
    "LCMXO2-1200": 343936,   # 2175 CFM + 512 UFM pages (Diamond JEDEC: QF343936)
}
CFM_PAGES = {"LCMXO2-1200": 2175}
PINS = {"TG100": 100, "SG32": 32, "TG144": 144, "MG132": 132}

# Diamond default feature row: 64 zero bits, then the 16 FEABITS as text
FEABITS_DEFAULT = "0000010001100000"
PREAMBLE = bytes([0xFF, 0xFF, 0xBD, 0xB3])


def read_bit(path):
    raw = open(path, "rb").read()
    i = 0
    if raw[:4] == b"LSCC":
        i = 4
    if raw[i:i + 2] != b"\xff\x00":
        sys.exit(f"{path}: not a Lattice .bit (no FF 00 header)")
    end = raw.index(b"\xff", i + 2)          # header strings end at 0xFF
    meta = [s.decode("latin1") for s in raw[i + 2:end].split(b"\x00") if s]
    data = raw[end + 1:]
    if data[:4] != PREAMBLE:
        sys.exit(f"{path}: expected preamble FF FF BD B3 after the header, got {data[:4].hex()}")
    return meta, data


def check_compressed(data):
    # LSC_PROG_INCR_CMP (0xB8) must precede the frames; 0x82 = uncompressed
    i = 4
    while i < len(data):
        c = data[i]
        if c == 0xB8:
            return True
        if c == 0x82:
            return False
        i += {0xFF: 1, 0x3B: 4, 0xE2: 8, 0x02: 12, 0x22: 8, 0x46: 4, 0x79: 4}.get(c, 1)
    return False


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("bit")
    ap.add_argument("jed")
    ap.add_argument("--device", default="LCMXO2-1200HC-5TG100C")
    ap.add_argument("--design", default=None)
    ap.add_argument("--feabits", default=FEABITS_DEFAULT)
    ap.add_argument("--usercode", default="00000000")
    ap.add_argument("--date", default=None, help="date string for the NOTE (default: now)")
    a = ap.parse_args()

    fam = "-".join(a.device.split("-")[:2])
    base = fam[:-2] if fam[-2:] in ("HC", "HE", "ZE") else fam
    if base not in DEVICES:
        sys.exit(f"unknown device {a.device}")
    qf = DEVICES[base]
    pkg = a.device.split("-")[-1]
    qp = next((n for k, n in PINS.items() if k in pkg), 0)
    if len(a.feabits) != 16 or set(a.feabits) - set("01"):
        sys.exit("--feabits must be 16 binary digits")

    meta, data = read_bit(a.bit)
    if not check_compressed(data):
        sys.exit("bitstream is not compressed: build it with ecppack --compress")
    rows = (len(data) + 15) // 16
    data = data + b"\xff" * (rows * 16 - len(data))
    if rows > CFM_PAGES[base]:
        sys.exit(f"bitstream needs {rows} pages, the CFM has {CFM_PAGES[base]}")
    total_rows = qf // 128

    bits = []
    for r in range(total_rows):
        if r < rows:
            chunk = data[16 * r:16 * r + 16]
            bits.append("".join(f"{b:08b}" for b in chunk))
        else:
            bits.append("0" * 128)

    # fuse checksum: 16-bit sum of the fuse bytes, fuse 0 = LSB of byte 0
    csum = 0
    for r in range(total_rows):
        if r < rows:
            for b in data[16 * r:16 * r + 16]:
                csum += int(f"{b:08b}"[::-1], 2)
    csum &= 0xFFFF

    date = a.date or datetime.datetime.now().strftime("%a %b %d %H:%M:%S %Y")
    design = a.design or a.bit
    out = []
    out.append("*")
    out.append("NOTE Open-source flow (yosys/nextpnr-machxo2/prjtrellis, scripts/bit2jed.py) JEDEC Compatible Fuse File.*")
    for m in meta:
        out.append(f"NOTE BIT HEADER: {m}*")
    out.append(f"NOTE DATE CREATED:\t{date}*")
    out.append(f"NOTE DESIGN NAME:\t{design}*")
    out.append(f"NOTE DEVICE NAME:\t{a.device}*")
    out.append(f"QP{qp}*")
    out.append(f"QF{qf}*")
    out.append("G0*")
    out.append("F0*")
    out.append("L000000")
    out.extend(bits[:rows])
    out.append("*")
    if rows < total_rows:
        out.append("NOTE END CONFIG DATA*")
        out.append(f"L{rows * 128:06d}")
        out.extend(bits[rows:])
        out.append("*")
    out.append(f"C{csum:04X}*")
    out.append("NOTE FEATURE_ROW*")
    out.append("E" + "0" * 64)
    out.append(a.feabits + "*")
    out.append("NOTE User Electronic Signature Data*")
    out.append(f"UH{a.usercode.upper()}*")
    body = "\r\n".join(out) + "\r\n"
    text = b"\x02" + body.encode("ascii") + b"\x03"
    tsum = sum(text) & 0xFFFF
    with open(a.jed, "wb") as f:
        f.write(text + f"{tsum:04X}\r\n".encode("ascii"))
    print(f"{a.jed}: {rows} config rows of {total_rows}, fuse checksum {csum:04X}")


if __name__ == "__main__":
    main()
