# mega65-keyboard-cpld

Program for the CPLD in the MEGA65 custom keyboard

## Build

The CPLD is a Lattice MachXO2 LCMXO2-1200HC-5TG100C; pins and IO standards
are in `megakey.lpf`. Two flows build the same deliverable: the package
`mega65-kbd-cpld-<version>.tgz` (Diamond) or `mega65-kbd-cpld-<version>-open.tgz`
(open flow) holding `impl1/megakey_impl1.jed` (configuration flash),
`impl1/megakey_impl1.bit` and `impl1/megakey_impl1.xcf` (programmer
project used by `program.sh`).

### Lattice Diamond

Make sure to edit env.sh to reflect your lattice-diamond installation and
provide a license.dat!

Use `./build.sh` to build the binary and package it.

### Open-source flow (no licence needed)

GHDL (VHDL to Verilog) -> yosys `synth_lattice -family xo2` -> nextpnr-machxo2
(reads `megakey.lpf` directly) -> ecppack (Project Trellis) -> JEDEC.

    scripts/setup_toolchain.sh   # once: builds the toolchain into toolchain/
    ./build_open.sh              # build, check and package
    tests/run_sim.sh             # simulations (RTL and gate level)

`scripts/setup_toolchain.sh` needs no root: it builds pinned prjtrellis
(with its MachXO2 database) and nextpnr (`-DARCH=machxo2`) into the
git-ignored `toolchain/install`, uses the system yosys if it is new enough
(else builds a pinned one), and expects `ghdl` (3.0 or later, with
`--synth`) on the PATH. Build dependencies: cmake, g++, python3 with headers,
Boost (program_options, filesystem, thread, iostreams, python3), Eigen3.

`./build_open.sh` writes intermediate files and reports to `build_open/`,
the deliverables to `impl1/` (as Diamond does) and packages them. It fails
unless:

* nextpnr meets timing at the OSCH frequency (24.18 MHz, read from
  `src/top.vhd`; GHDL drops the `NOM_FREQ` attribute, so the build sets it
  on the netlist and checks it in the bitstream);
* every port's pin, IO type, direction and pull mode in the final bitstream
  match `megakey.lpf` (checked bit by bit with Project Trellis; report in
  `impl1/megakey_impl1_open_pins.txt`).

The JEDEC file is made from the compressed bitstream by `scripts/bit2jed.py`
(the configuration flash holds the bitstream itself), with Diamond's default
feature row (JTAG port enabled, so the CPLD stays reprogrammable over JTAG).
It is programmed like a Diamond one: `./program.sh` (Diamond), the
standalone Lattice Programmer with `impl1/megakey_impl1.xcf`, or e.g.
`openFPGALoader -f impl1/megakey_impl1.jed`.

`tests/run_sim.sh` runs `tests/tb_type3_uart.vhd` with GHDL (type-3 UART
framing and 2 Mb/s bit timing at the nominal OSCH frequency and at both ends
of its +/-5.5 % tolerance) and, after `./build_open.sh`, simulates the
synthesised netlist with CXXRTL under the same stimulus and compares every
output change with the RTL.

### Programming

Use `./program.sh` to program the binary to the keyboard CPLD. Attention!
This requires you to hotwire a JTAG to the keyboard! The keyboard must not
be connected to the MEGA65 mainboard.

Use `./clean.sh` to remove files that where build. Also removes the archive!


## Keyboard type 3 (branch `type3`)

Besides the MK-I synchronous protocol (unchanged, works on every MEGA65)
this firmware speaks keyboard type 3: an asynchronous 2 Mb/s UART mode for
keyboard cables up to 3 m, used by the FPGA-DUT-Manager supervisor. The
protocol is specified in FPGA-DUT-Manager `docs/adrs/0014-keyboard-type3-async.md`
(issue 0046). OSCH runs at 24.18 MHz; the MK-I logic runs on a clock enable
at the old 12.09 MHz rate. Simulation (nvc) lives in FPGA-DUT-Manager:
`tb_megakey_mk1_compat` (MK-I identical to 2ed09bd), `tb_kbd_t3_host`,
`tb_kbd_phys_host`.
